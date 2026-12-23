-- Steps: programs that follow the change stream, look at the changes they want, and write back to the graph, where what they
-- write is a change that the next step may want. Each runs as a principal of its own, made with it, which is given access to
-- boards like anyone else. How far a step has read is kept for each board, so one it is given later is read from its beginning.
set search_path = graphboard, public;

create table step (
  name text primary key check (name ~ '^[a-z0-9][a-z0-9_.-]{0,59}$'),
  principal uuid not null unique references principal on delete cascade,
  runs text not null check (runs <> ''), -- the name of a built-in, or a URL
  key_from text check (key_from ~ '^GRAPHBOARD_STEP_[A-Z0-9_]+$'), -- the environment variable that holds the URL's key, never the key
  board uuid references board on delete cascade, -- only this one, or all it may read
  wants jsonb not null default '{}',
  active boolean not null default true,
  round int not null default 1, -- counts the times it was started from the beginning, so that a batch from before moves nothing
  handled bigint not null default 0,
  added bigint not null default 0,
  ran_at timestamptz,
  created_at timestamptz not null default now()
);
create table step_at (
  step text not null references step on delete cascade,
  board uuid not null references board on delete cascade,
  tx xid8 not null default '0', seq bigint not null default 0,
  -- of this board alone, so that what goes wrong on one board holds up no other
  failed int not null default 0, -- times in a row, up to now
  error text, error_at timestamptz, -- the last one
  retry_at timestamptz,
  primary key (step, board)
);
create index on change (board, tx, seq);
create index on passage (board);

-- its principal goes with it, also when the board it was limited to is removed
create function step_gone() returns trigger language plpgsql security definer set search_path = graphboard, public, pg_temp as
  $$ begin delete from principal where id = old.principal; return null; end $$;
create trigger step_gone after delete on step for each row execute function step_gone();

alter table step enable row level security;
create policy manage on step for all using (is_admin()) with check (is_admin());
alter table step_at enable row level security;
create policy manage on step_at for all using (is_admin()) with check (is_admin());
grant select, insert, update, delete on step to graphboard_app;
grant select, delete, update (retry_at) on step_at to graphboard_app;

-- What follows is for the server itself, which runs the steps: a step's principal may do none of it.

-- the steps that have something to read, each with the board whose next change is the oldest, and how far it has read there
create function steps_due() returns table (name text, principal uuid, runs text, key_from text, wants jsonb, round int,
    board uuid, board_name text, tx text, seq bigint)
  language sql stable security definer set search_path = graphboard, public, pg_temp as $$
  select s.name, s.principal, s.runs, s.key_from, s.wants, s.round, u.board, b.name, u.tx::text, u.seq
    from step s cross join lateral (
      select l.board, coalesce(a.tx, '0') as tx, coalesce(a.seq, 0) as seq
        from level(s.principal) l left join step_at a on a.step = s.name and a.board = l.board
       cross join lateral (select c.tx, c.seq from change c
                            where c.board = l.board and (c.tx, c.seq) > (coalesce(a.tx, '0'), coalesce(a.seq, 0))
                              and c.tx < pg_snapshot_xmin(pg_current_snapshot()) order by c.tx, c.seq limit 1) next
       where l.rank >= 1 and (s.board is null or s.board = l.board) and (a.retry_at is null or a.retry_at <= clock_timestamp())
       order by next.tx, next.seq limit 1) u join board b on b.id = u.board
   where s.active $$;

-- a batch has been handled: the place moves, forward only
create function step_done(step_name text, in_round int, in_board uuid, to_tx xid8, to_seq bigint, had bigint, gave bigint) returns void
  language plpgsql security definer set search_path = graphboard, public, pg_temp as $$ begin
  update step set handled = handled + had, added = added + gave,
         ran_at = case when had > 0 then clock_timestamp() else ran_at end where name = step_name and round = in_round;
  if not found then return; end if;
  insert into step_at as a select step_name, id, to_tx, to_seq from board where id = in_board
  on conflict (step, board) do update set tx = excluded.tx, seq = excluded.seq, failed = 0, retry_at = null
   where (a.tx, a.seq) < (excluded.tx, excluded.seq);
end $$;

-- a batch was not: the place stays, and the next try comes after 1, 2, 4 ... seconds, at most 300, which it returns
create function step_failed(step_name text, in_round int, in_board uuid, why text) returns int
  language sql security definer set search_path = graphboard, public, pg_temp as $$
  insert into step_at as a (step, board, failed, error, error_at, retry_at)
  select s.name, b.id, 1, left(why, 500), clock_timestamp(), clock_timestamp() + interval '1 second'
    from step s join board b on b.id = in_board where s.name = step_name and s.round = in_round
  on conflict (step, board) do update set failed = a.failed + 1, error = excluded.error, error_at = excluded.error_at,
         retry_at = excluded.error_at + make_interval(secs => least(300, 2 ^ least(a.failed, 10)))
  returning least(300, 2 ^ least(failed - 1, 10))::int $$;

-- a built-in, made at the start if there is none and nobody has its name
create function step_made(step_name text, step_wants jsonb) returns void
  language sql security definer set search_path = graphboard, public, pg_temp as $$
  with p as (insert into principal (name, kind) values (step_name, 'agent') on conflict do nothing returning id)
  insert into step (name, principal, runs, wants) select step_name, id, step_name, step_wants from p $$;

revoke execute on function step_gone(), steps_due(), step_done(text, int, uuid, xid8, bigint, bigint, bigint),
  step_failed(text, int, uuid, text), step_made(text, jsonb) from public;
-- the server's own login, which 004 makes too: the two files may come in either order
do $$ begin
  if not exists (select from pg_roles where rolname = 'graphboard_server') then create role graphboard_server noinherit; end if;
end $$;
grant execute on function steps_due(), step_done(text, int, uuid, xid8, bigint, bigint, bigint), step_failed(text, int, uuid, text),
  step_made(text, jsonb) to graphboard_server;

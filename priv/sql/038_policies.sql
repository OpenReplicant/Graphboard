-- A change says what was there before, so that "became late" can be told from "is late"; and a step may have a policy: which changes matter,
-- what must be so in the graph around them, and the message that is then given (`Graphboard.Policy`).
set search_path = graphboard, public;

alter table change add was jsonb; -- of a thing, link or document that was changed: what was another, as it was before

create or replace function record_change() returns trigger language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare r record; begin
  r := case when tg_op = 'DELETE' then old else new end;
  -- the board itself is being removed
  if tg_op = 'DELETE' and not exists (select from board where id = r.board) then return null; end if;
  if tg_op = 'UPDATE' and to_jsonb(old) - 'updated_at' = to_jsonb(new) - 'updated_at' then return null; end if;
  if tg_op = 'DELETE' then update change set data = kind_only(data), was = null where id = old.id; end if;
  insert into change (board, op, what, id, by, data, was) values (r.board,
    case tg_op when 'INSERT' then 'added' when 'UPDATE' then 'changed' else 'removed' end, tg_table_name, r.id, me(),
    case tg_op when 'DELETE' then kind_only(to_jsonb(old)) else to_jsonb(r) - 'words' - 'embedding' - 'text' - 'board' end,
    case tg_op when 'UPDATE' then (select jsonb_object_agg(key, value) from jsonb_each(to_jsonb(old) - 'words' - 'embedding' - 'text' - 'board' - 'updated_at')
                                    where value is distinct from to_jsonb(new) -> key) end);
  return null;
end $$;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Message', 'thing', 'common', 0.3, 'https://schema.org/Message', 'something that a policy tells whoever follows the board');

alter table step add policy jsonb, add check (runs <> 'board' or policy is not null);

drop function steps_due();
create function steps_due() returns table (name text, principal uuid, runs text, key_from text, wants jsonb, policy jsonb, created_at timestamptz, round int,
    board uuid, board_name text, tx text, seq bigint)
  language sql stable security definer set search_path = graphboard, public, pg_temp as $$
  select s.name, s.principal, s.runs, s.key_from, s.wants, s.policy, s.created_at, s.round, u.board, b.name, u.tx::text, u.seq
    from step s cross join lateral (
      select l.board, coalesce(a.tx, '0') as tx, coalesce(a.seq, 0) as seq
        from level(s.principal) l left join step_at a on a.step = s.name and a.board = l.board
       cross join lateral (select c.tx, c.seq from change c
                            where c.board = l.board and (c.tx, c.seq) > (coalesce(a.tx, '0'), coalesce(a.seq, 0))
                              and c.tx < pg_snapshot_xmin(pg_current_snapshot()) order by c.tx, c.seq limit 1) next
       where l.rank >= 1 and (s.board is null or s.board = l.board) and (a.retry_at is null or a.retry_at <= clock_timestamp())
       order by next.tx, next.seq limit 1) u join board b on b.id = u.board
   where s.active $$;
revoke execute on function steps_due() from public;
grant execute on function steps_due() to graphboard_server;

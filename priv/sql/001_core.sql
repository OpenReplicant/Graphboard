-- The graph, who may see it, and what changes in it. Rules are here, so that every program that reads or writes keeps them:
-- a request runs as the role graphboard_app with graphboard.principal set, and row security does the rest.
create extension if not exists vector;
create extension if not exists pg_trgm;
create extension if not exists graph;
create schema if not exists graphboard;
set search_path = graphboard, public;

do $$ begin
  if not exists (select from pg_roles where rolname = 'graphboard_app') then create role graphboard_app nologin; end if;
end $$;

-- who: a person, a program, or a role that others are members of
create table principal (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (name <> ''),
  kind text not null default 'person' check (kind in ('person', 'agent', 'role')),
  admin boolean not null default false,
  key_hash bytea unique,
  created_at timestamptz not null default now()
);
create table member (
  principal uuid not null references principal on delete cascade,
  role uuid not null references principal on delete cascade,
  primary key (principal, role), check (principal <> role)
);

-- a board is what is shared or kept apart (what Cognee calls a dataset)
create table board (
  id uuid primary key default gen_random_uuid(),
  name text not null unique check (name <> ''),
  about text not null default '',
  owner uuid not null references principal,
  created_at timestamptz not null default now()
);
create table access (
  board uuid not null references board on delete cascade,
  principal uuid not null references principal on delete cascade,
  level text not null check (level in ('read', 'write', 'manage')),
  primary key (board, principal)
);

-- what text came in, cut into passages
create table document (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  uri text not null,
  title text not null default '',
  hash text not null,
  said_at timestamptz,
  created_at timestamptz not null default now(),
  unique (board, uri)
);
create table passage (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  document uuid not null references document on delete cascade,
  n int not null,
  head text not null default '', -- where in the document: its title and the headings above
  text text not null,
  words tsvector generated always as (to_tsvector('english', head || ' ' || text)) stored,
  embedding vector(1024),
  unique (document, n)
);
create index on passage using gin (words);
create index on passage using hnsw (embedding vector_cosine_ops);

-- the ontology: what kinds of things and links there are. `spread` is how much of a thing's activation such a link passes on
create table term (
  name text primary key check (name <> ''),
  kind text not null check (kind in ('thing', 'link')),
  parent text references term,
  source text, target text,
  spread real not null default 0.5 check (spread between 0 and 1),
  iri text, about text not null default ''
);

create table node (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  type text not null references term,
  key text not null check (key <> ''),
  name text not null,
  props jsonb not null default '{}',
  status text not null default 'confirmed' check (status in ('provisional', 'confirmed', 'retired')),
  origin text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (board, type, key)
);
create index on node using gin (name gin_trgm_ops);
create index on node (lower(name));
create index on node (lower(key));

alter table document add about uuid references node on delete set null; -- what it is about, if one thing
create index on document (about);
create table edge (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  source uuid not null references node on delete cascade,
  target uuid not null references node on delete cascade,
  relation text not null references term,
  props jsonb not null default '{}',
  status text not null default 'confirmed' check (status in ('provisional', 'confirmed', 'retired')),
  origin text not null,
  created_at timestamptz not null default now(),
  unique (source, relation, target)
);
create index on edge (target);
create index on edge (board);

-- where a thing is named, so that every node leads back to words somebody wrote
create table mention (
  passage uuid not null references passage on delete cascade,
  node uuid not null references node on delete cascade,
  board uuid not null references board on delete cascade,
  primary key (passage, node)
);
create index on mention (node);

-- A link belongs to a board of its own choice, and may join things of two others: that is how what is private is tied to what
-- is shared. Whoever writes it must be able to see both ends; whoever cannot see an end does not see the link lead anywhere.
create function ends_seen() returns trigger language plpgsql set search_path = graphboard, public as $$ declare ok boolean; begin
  case tg_table_name
    when 'edge' then
      ok := exists (select from node where id = new.source) and exists (select from node where id = new.target);
    when 'mention' then
      ok := exists (select from node where id = new.node)
            and exists (select from passage where id = new.passage and board = new.board);
    when 'passage' then
      ok := exists (select from document where id = new.document and board = new.board);
  end case;
  if not ok then raise exception 'what this % joins is not there', tg_table_name using errcode = '23503'; end if;
  return new;
end $$;
create trigger ends_seen before insert or update on edge for each row execute function ends_seen();
create trigger ends_seen before insert or update on passage for each row execute function ends_seen();
create trigger ends_seen before insert or update on mention for each row execute function ends_seen();

-- the change stream. `tx` is there because numbers are given out before a transaction commits: whoever reads in order of
-- (tx, seq), and only what is older than the oldest transaction still running, misses nothing
create table change (
  seq bigint generated always as identity primary key,
  tx xid8 not null default pg_current_xact_id(),
  at timestamptz not null default clock_timestamp(),
  board uuid not null references board on delete cascade,
  op text not null check (op in ('added', 'changed', 'removed')),
  what text not null,
  id uuid not null,
  by uuid,
  data jsonb not null
);
create index on change (tx, seq);

create function me() returns uuid language sql stable as
  $$ select nullif(current_setting('graphboard.principal', true), '')::uuid $$;

create function record_change() returns trigger language plpgsql security definer set search_path = graphboard, public as $$
declare r record; begin
  r := case when tg_op = 'DELETE' then old else new end;
  -- the board itself is being removed
  if tg_op = 'DELETE' and not exists (select from board where id = r.board) then return null; end if;
  if tg_op = 'UPDATE' and to_jsonb(old) - 'updated_at' = to_jsonb(new) - 'updated_at' then return null; end if;
  insert into change (board, op, what, id, by, data) values (r.board,
    case tg_op when 'INSERT' then 'added' when 'UPDATE' then 'changed' else 'removed' end, tg_table_name, r.id, me(),
    to_jsonb(r) - 'words' - 'embedding' - 'text' - 'board');
  return null;
end $$;
create trigger change after insert or update or delete on node for each row execute function record_change();
create trigger change after insert or update or delete on edge for each row execute function record_change();
create trigger change after insert or update or delete on document for each row execute function record_change();
create function ring() returns trigger language plpgsql as $$ begin perform pg_notify('graphboard', ''); return null; end $$;
create trigger ring after insert on change for each statement execute function ring();

-- who may do what
create function level(p uuid) returns table (board uuid, rank int) language sql stable security definer
  set search_path = graphboard, public as $$
  select d, max(r) from (
    select id d, 3 r from board where owner = p or exists (select from principal where id = p and admin)
    union all
    select a.board, case a.level when 'read' then 1 when 'write' then 2 else 3 end from access a
     where a.principal = p or a.principal in (select role from member where principal = p)) x group by d $$;
create function may(at_least int) returns setof uuid language sql stable security definer set search_path = graphboard, public as
  $$ select board from level(me()) where rank >= at_least $$;
create function is_admin() returns boolean language sql stable security definer set search_path = graphboard, public as
  $$ select coalesce((select admin from principal where id = me()), false) $$;

do $$ declare t text; begin
  foreach t in array array['document', 'passage', 'node', 'edge', 'mention'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy read on %I for select using (board in (select may(1)))', t);
    execute format('create policy add on %I for insert with check (board in (select may(2)))', t);
    execute format('create policy change on %I for update using (board in (select may(2))) with check (board in (select may(2)))', t);
    execute format('create policy remove on %I for delete using (board in (select may(2)))', t);
  end loop;
end $$;
alter table change enable row level security;
create policy read on change for select using (board in (select may(1)));
alter table board enable row level security;
-- the owner too by the row itself: a new one is read back before the function can see it
create policy read on board for select using (owner = me() or id in (select may(1)));
create policy add on board for insert with check (owner = me());
create policy change on board for update using (id in (select may(3))) with check (owner = me() or is_admin());
create policy remove on board for delete using (id in (select may(3)));
alter table access enable row level security;
create policy read on access for select using (principal = me() or board in (select may(3)));
create policy manage on access for all using (board in (select may(3))) with check (board in (select may(3)));
alter table principal enable row level security;
create policy read on principal for select using (true);
create policy manage on principal for all using (is_admin()) with check (is_admin());
alter table member enable row level security;
create policy read on member for select using (principal = me() or is_admin());
create policy manage on member for all using (is_admin()) with check (is_admin());
alter table term enable row level security;
create policy read on term for select using (true);
create policy manage on term for all using (is_admin()) with check (is_admin());

grant usage on schema graphboard to graphboard_app;
grant select, insert, update, delete on document, passage, node, edge, mention, board, access, member, term to graphboard_app;
grant select on change to graphboard_app;
grant select (id, name, kind, admin, created_at), insert, update, delete on principal to graphboard_app;
revoke execute on function level(uuid) from public;

-- who holds this key? Asked before a principal is known, so it is not under row security
create function whose(hash bytea) returns uuid language sql stable security definer set search_path = graphboard, public as
  $$ select id from principal where key_hash = hash $$;

-- changes after a place in the stream, oldest first
create function changes(after_tx xid8, after_seq bigint, most int) returns setof change language sql stable
  set search_path = graphboard, public as $$
  select * from change where (tx, seq) > (after_tx, after_seq) and tx < pg_snapshot_xmin(pg_current_snapshot())
   order by tx, seq limit most $$;

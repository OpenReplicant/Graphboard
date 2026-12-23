-- What is true now, what was done, and what is expected of it. After SOSA (W3C): an observation is of a thing and one property of it, with a
-- result; an actuation is the same, made so by somebody.
set search_path = graphboard, public;

-- one row for each time a value changed, or somebody changed it. It held from `at` until the next one of the same thing and property
create table observation (
  id bigint generated always as identity primary key,
  board uuid not null references board on delete cascade,
  node uuid not null references node on delete cascade,
  property text not null check (length(property) between 1 and 60),
  value text not null check (length(value) <= 200),
  at timestamptz not null,
  seen_at timestamptz not null, -- when it was last looked at and still so
  acted boolean not null default false,
  by uuid default me()
);
create index on observation (node, property, at desc);
create index on observation (board, at desc);

-- When a thing's `property` becomes `value`, then `effect_property` becomes `effect_value` for the thing itself, and for all that is reached
-- from it over `links`, `way`, within so many seconds.
create table rule (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  name text not null,
  property text not null, value text not null,
  links text[] not null default '{}', way text not null default 'in' check (way in ('in', 'out', 'both')),
  effect_property text not null, effect_value text not null,
  within real not null check (within > 0),
  status text not null default 'confirmed' check (status in ('confirmed', 'provisional', 'retired')),
  unique (board, name)
);

create table prediction (
  id bigint generated always as identity primary key,
  board uuid not null references board on delete cascade,
  cause bigint not null references observation on delete cascade,
  rule uuid not null references rule on delete cascade,
  source uuid not null references node on delete cascade, -- the thing that something happened to
  target uuid not null references node on delete cascade, -- the thing it is expected of
  distance int not null,
  p real not null,             -- how likely it was thought to be, before
  due timestamptz not null,
  held boolean,                -- did it? null until it is known
  unique (cause, rule, target)
);
create index on prediction (board) where held is null;
create index on prediction (rule, target);

do $$ declare t text; begin
  foreach t in array array['observation', 'rule', 'prediction'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy read on %I for select using (board in (select may(1)))', t);
    execute format('create policy write on %I for all using (board in (select may(2))) with check (board in (select may(2)))', t);
    execute format('grant select, insert, update, delete on %I to graphboard_app', t);
  end loop;
end $$;
-- and only of what one may see: the foreign key alone would tell whether there is such a thing
create policy seen on observation as restrictive for insert with check (exists (select from node n where n.id = node));
create policy seen on prediction as restrictive for insert with check (exists (select from node n where n.id = source) and exists (select from node n where n.id = target));

-- what a thing is an example of, or else its kind: what is learned of one is a first guess for another
create function classes(thing uuid) returns uuid[] language sql stable set search_path = graphboard, public, pg_temp as
  $$ select coalesce(array_agg(target order by target), '{}') from edge where source = thing and relation = 'is_a' and status <> 'retired' $$;

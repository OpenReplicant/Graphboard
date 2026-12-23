-- What should be so: an invoice is paid within 30 days, each part has an owner, payments go on coming. How each thing stands is worked out each time
-- from what the graph says of it and what was last observed, so what is put right is simply so. What is not as expected has a `Discrepancy` in the
-- graph for as long as that is so.
set search_path = graphboard, public;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Discrepancy', 'thing', 'common', 0.5, 'http://www.w3.org/ns/shacl#ValidationResult', 'something that is not as it was expected to be');

create table expectation (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  name text not null check (length(name) between 1 and 100),
  type text not null references term on update cascade,     -- of things of this kind,
  key text,                                                 -- this one alone, or all
  part_of text[] check (cardinality(part_of) = 2),          -- in this one (its kind and key), or anywhere,
  fits jsonb not null default '{}', unless jsonb not null default '{}', -- that have, or have not, one of these values
  start jsonb, days int check (days between 0 and 3650),    -- so many days from this day,
  done jsonb,                                               -- this is so: see `expected`
  check ((start is null) = (days is null) and (start is not null or done is not null)),
  day_order text check (day_order in ('dmy', 'mdy')),       -- how 03/04/2026 is read; without it, it is not
  alike text,                                               -- the property by which things are compared, such as the customer
  active boolean not null default true,
  by uuid default me() references principal on delete set null, -- it is checked with the rights of this one
  checked_tx xid8, checked_seen bigint, checked_on date, error text,
  unique (board, name)
);
alter table expectation enable row level security;
create policy read on expectation for select using (board in (select may(1)));
-- nobody makes one that is checked with the rights of another
create policy add on expectation for insert with check (board in (select may(2)) and by = me());
create policy change on expectation for update using (board in (select may(2))) with check (board in (select may(2)) and by = me());
create policy remove on expectation for delete using (board in (select may(2)));
grant select, delete, insert (board, name, type, key, part_of, fits, unless, start, days, done, day_order, alike, active),
  update (type, key, part_of, fits, unless, start, days, done, day_order, alike, active, by) on expectation to graphboard_app;

-- what a thing says under this name: in its cells when it is a row, or else among its properties
create function said(props jsonb, name text) returns text language sql immutable as
  $$ select nullif(btrim(coalesce(props -> 'cells' ->> name, props ->> name)), '') $$;

create function has_one(props jsonb, wanted jsonb) returns boolean language sql immutable set search_path = graphboard, pg_temp as
  $$ select coalesce(bool_or(lower(said(props, w.key)) = lower(v)), false) from jsonb_each(wanted) w, jsonb_array_elements_text(w.value) v $$;
create function has_all(props jsonb, wanted jsonb) returns boolean language sql immutable set search_path = graphboard, pg_temp as
  $$ select coalesce(bool_and(has_one(props, jsonb_build_object(w.key, w.value))), true) from jsonb_each(wanted) w $$;

-- the day that a text says, or null when it is none, or may be two
create function day(words text, day_order text) returns date language plpgsql immutable as $$
declare p text[]; y int; m int; d int; begin
  p := regexp_match(words, '^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?:$|[T ])');
  if p is not null then
    y := p[1]; m := p[2]; d := p[3];
  else
    p := regexp_match(words, '^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4}|\d{2})(?:$|[T ])');
    if p is null then return null; end if;
    y := p[3]; if y < 100 then y := y + 2000; end if;
    if day_order = 'dmy' then d := p[1]; m := p[2];
    elsif day_order = 'mdy' then m := p[1]; d := p[2];
    else return null; end if;
  end if;
  if y < 1 or m not between 1 and 12 or d < 1 or d > extract(day from make_date(y, m, 1) + interval '1 month - 1 day') then return null; end if;
  return make_date(y, m, d);
end $$;

-- How each thing stands. With `start` and `done`, that it is done in so many days: `met`, `met_late`, `waiting` or `late`. With `done` alone, that it
-- is so at any time: `met` or `missing`. With `start` alone, that it comes again in so many days, the last one counts: `waiting` or `late`. Then there is
-- `undated`, when there is no day to begin from, and `unreadable`, when a day is not understood (`bad`), which is told and never taken for late.
-- `start` and `done` are each one of
--   {"property": "Paid on"}                       the day in it; when there is no `start`, any value
--   {"property": "Status", "is": ["paid"]}        that it is one of these (only `done`)
--   {"link": "refers_to", "way": "in", "part_of": ["Table", KEY], "property": "Date"}   that such a thing is linked to it, on that day
create function expected(of uuid, today date) returns table (node uuid, type text, key text, name text, state text, started date, due date,
    done_on date, alike text, bad text)
  language sql stable set search_path = graphboard, pg_temp as $$
  with x as (select * from expectation where id = of),
  -- what is known of each: what was last observed, and what it says of itself
  known as (
    select n.id, n.type, n.key, n.name, n.props || coalesce((select jsonb_object_agg(s.property, s.value) from (
             select distinct on (v.property) v.property, v.value from observation v where v.node = n.id and v.board = x.board
              order by v.property, v.at desc, v.id desc) s), '{}') as props
      from x join node n on n.board = x.board and n.type = x.type and (x.key is null or n.key = x.key) and n.status <> 'retired'
     where x.part_of is null or exists (select from edge e join node w on w.id = e.target where e.source = n.id and e.relation = 'part_of'
                                           and e.status <> 'retired' and w.board = x.board and w.type = x.part_of[1] and w.key = x.part_of[2])),
  things as (select k.*, said(k.props, x.alike) as alike from x, known k where has_all(k.props, x.fits) and not has_one(k.props, x.unless)),
  parts as (select 'start' as part, start as what from x where start is not null union all select 'done', done from x where done is not null),
  -- each thing, with what it says for each part, and again for each that is linked to it. They are put together by grouping and not by a join, which
  -- is slow for some thousands that were added a moment ago, of which Postgres has no statistics yet
  words as (
    select t.id, t.type, t.key, t.name, t.alike, p.part, p.what, case when not p.what ? 'link' then said(t.props, p.what ->> 'property') end as v
      from things t, parts p
    union all
    select t.id, t.type, t.key, t.name, t.alike, p.part, p.what, case when p.what ? 'property' then said(o.props || coalesce((
             select jsonb_build_object(v.property, v.value) from observation v where v.node = o.id and v.board = x.board
                and v.property = p.what ->> 'property' order by v.at desc, v.id desc limit 1), '{}'), p.what ->> 'property') else '' end
      from x, parts p, things t join edge e on t.id in (e.source, e.target) join node o on o.id in (e.source, e.target) and o.id <> t.id
     where e.relation = p.what ->> 'link' and e.status <> 'retired' and o.board = x.board and o.status <> 'retired'
       and case p.what ->> 'way' when 'out' then e.source = t.id else e.target = t.id end
       and (not p.what ? 'part_of' or exists (select from edge b join node w on w.id = b.target where b.source = o.id and b.relation = 'part_of'
                                                and b.status <> 'retired' and w.board = x.board
                                                and w.type = p.what -> 'part_of' ->> 0 and w.key = p.what -> 'part_of' ->> 1))),
  read as (
    select w.*, x.start is not null and not w.what ? 'is' and v <> '' as dated, day(v, x.day_order) as on_day,
           exists (select from jsonb_array_elements_text(w.what -> 'is') i where lower(i) = lower(v)) as one_of
      from words w, x),
  o as (
    select id, type, key, name, alike,
           max(on_day) filter (where part = 'start') as started,
           min(v) filter (where part = 'start' and on_day is null) as bad_start,
           min(on_day) filter (where part = 'done' and dated) as done_on,
           coalesce(bool_or(case when what ? 'is' then one_of when dated then on_day is not null else true end)
             filter (where part = 'done' and v is not null), false) as is_done,
           min(v) filter (where part = 'done' and dated and on_day is null) as bad
      from read group by 1, 2, 3, 4, 5)
  select o.id, o.type, o.key, o.name,
         case when x.start is null then case when is_done then 'met' else 'missing' end
              when started is null then case when bad_start is null then 'undated' else 'unreadable' end
              when is_done and done_on > started + x.days then 'met_late'
              when is_done then 'met'
              when bad is not null then 'unreadable'
              when today > started + x.days then 'late' else 'waiting' end,
         started, started + x.days, done_on, o.alike, case when started is null and x.start is not null then bad_start else bad end
    from o, x $$;

-- For the server itself. Those to be checked: something changed on their board since or was observed, or it is another day
create function expectations_due(today date) returns table (id uuid, board uuid, by uuid)
  language sql stable security definer set search_path = graphboard, public, pg_temp as $$
  select e.id, e.board, e.by from expectation e
   where e.active and e.by is not null and (e.checked_tx is null or e.checked_on is distinct from today
      or exists (select from change c where c.board = e.board and c.tx >= e.checked_tx)
      -- those of a board are written one after another, so none comes later with a lower number (`Graphboard.World.observe/3`)
      or exists (select from observation o where o.board = e.board and o.id > e.checked_seen))
   order by e.checked_on nulls first, e.id $$;
create index on observation (board, id);
create function expectation_checked(of uuid, tx xid8, seen bigint, today date, why text) returns void
  language sql security definer set search_path = graphboard, public, pg_temp as
  $$ update expectation set checked_tx = tx, checked_seen = seen, checked_on = today, error = left(why, 500) where id = of $$;
revoke execute on function expectations_due(date), expectation_checked(uuid, xid8, bigint, date, text) from public;
grant execute on function expectations_due(date), expectation_checked(uuid, xid8, bigint, date, text) to graphboard_server;

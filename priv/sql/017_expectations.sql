-- What should have happened by a day: an invoice is paid within 30 days of its date. How each thing stands is worked out from what the graph says of
-- it each time, so a date that is corrected is simply another date. What is late has a `Discrepancy` in the graph for as long as it is.
set search_path = graphboard, public;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Discrepancy', 'thing', 'common', 0.5, 'http://www.w3.org/ns/shacl#ValidationResult', 'something that was expected by a day and has not come');

create table expectation (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  name text not null check (length(name) between 1 and 100),
  type text not null references term on update cascade,     -- of things of this kind,
  part_of text[] check (cardinality(part_of) = 2),          -- in this one (its kind and key), or anywhere,
  fits jsonb not null default '{}', unless jsonb not null default '{}', -- that have, or have not, one of these values
  start text not null,                                      -- so many days from the day in this property
  days int not null check (days between 0 and 3650),
  done jsonb not null,                                      -- this is so: see `expected`
  day_order text check (day_order in ('dmy', 'mdy')),       -- how 03/04/2026 is read; without it, it is not
  alike text,                                               -- the property by which things are compared, such as the customer
  active boolean not null default true,
  by uuid default me() references principal on delete set null, -- it is checked with the rights of this one
  checked_tx xid8, checked_on date, error text,
  unique (board, name)
);
alter table expectation enable row level security;
create policy read on expectation for select using (board in (select may(1)));
-- nobody makes one that is checked with the rights of another
create policy add on expectation for insert with check (board in (select may(2)) and by = me());
create policy change on expectation for update using (board in (select may(2))) with check (board in (select may(2)) and by = me());
create policy remove on expectation for delete using (board in (select may(2)));
grant select, delete, insert (board, name, type, part_of, fits, unless, start, days, done, day_order, alike, active),
  update (type, part_of, fits, unless, start, days, done, day_order, alike, active, by) on expectation to graphboard_app;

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

-- How each thing stands: `met`, `met_late`, `waiting`, `late`; `undated` when it has no day to begin from; `unreadable` when a day is not
-- understood (`bad`), which is told and never taken for late. `done` is one of
--   {"property": "Paid on"}                       when that day is there
--   {"property": "Status", "is": ["paid"]}        when it is one of these
--   {"link": "refers_to", "way": "in", "part_of": ["Table", KEY], "property": "Date"}   when such a thing is linked to it, on that day
create function expected(of uuid, today date) returns table (node uuid, type text, key text, name text, state text, started date, due date,
    done_on date, alike text, bad text)
  language sql stable set search_path = graphboard, pg_temp as $$
  with x as (select * from expectation where id = of),
  things as (
    select n.id, n.type, n.key, n.name, said(n.props, x.start) as s, day(said(n.props, x.start), x.day_order) as started, said(n.props, x.alike) as alike,
           case when not x.done ? 'link' then said(n.props, x.done ->> 'property') end as v
      from x join node n on n.board = x.board and n.type = x.type and n.status <> 'retired'
     where (x.part_of is null or exists (select from edge e join node w on w.id = e.target where e.source = n.id and e.relation = 'part_of'
                                            and w.board = x.board and w.type = x.part_of[1] and w.key = x.part_of[2]))
       and has_all(n.props, x.fits) and not has_one(n.props, x.unless)),
  -- each thing, and again for each that is linked to it. They are put together by grouping and not by a join, which is slow for some thousands
  -- that were added a moment ago, of which Postgres has no statistics yet
  said_of as (
    select * from things
    union all
    select t.id, t.type, t.key, t.name, t.s, t.started, t.alike, case when x.done ? 'property' then said(o.props, x.done ->> 'property') else '' end
      from x, things t join edge e on t.id in (e.source, e.target) join node o on o.id in (e.source, e.target) and o.id <> t.id
     where x.done ? 'link' and e.relation = x.done ->> 'link' and e.status <> 'retired' and o.board = x.board and o.status <> 'retired'
       and case x.done ->> 'way' when 'out' then e.source = t.id else e.target = t.id end
       and (not x.done ? 'part_of' or exists (select from edge p join node w on w.id = p.target where p.source = o.id and p.relation = 'part_of'
                                                and w.board = x.board and w.type = x.done -> 'part_of' ->> 0 and w.key = x.done -> 'part_of' ->> 1))),
  o as (
    select t.id, t.type, t.key, t.name, t.s, t.started, t.alike, min(x.days) as days,
           min(day(v, x.day_order)) filter (where not x.done ? 'is') as done_on,
           bool_or(case when x.done ? 'is' then exists (select from jsonb_array_elements_text(x.done -> 'is') w where lower(w) = lower(v))
                        when v = '' then true else day(v, x.day_order) is not null end) filter (where v is not null) as done,
           min(v) filter (where not x.done ? 'is' and v <> '' and day(v, x.day_order) is null) as bad
      from said_of t, x group by 1, 2, 3, 4, 5, 6, 7)
  select id, type, key, name,
         case when s is null then 'undated'
              when started is null then 'unreadable'
              when done and done_on > started + days then 'met_late'
              when done then 'met'
              when bad is not null then 'unreadable'
              when today > started + days then 'late' else 'waiting' end,
         started, started + days, done_on, alike, case when started is null then s else bad end
    from o $$;

-- For the server itself. Those to be checked: something changed on their board since, or it is another day
create function expectations_due(today date) returns table (id uuid, board uuid, by uuid)
  language sql stable security definer set search_path = graphboard, public, pg_temp as $$
  select e.id, e.board, e.by from expectation e
   where e.active and e.by is not null and (e.checked_tx is null or e.checked_on is distinct from today
      or exists (select from change c where c.board = e.board and c.tx >= e.checked_tx))
   order by e.checked_on nulls first, e.id $$;
create function expectation_checked(of uuid, tx xid8, today date, why text) returns void
  language sql security definer set search_path = graphboard, public, pg_temp as
  $$ update expectation set checked_tx = tx, checked_on = today, error = left(why, 500) where id = of $$;
revoke execute on function expectations_due(date), expectation_checked(uuid, xid8, date, text) from public;
grant execute on function expectations_due(date), expectation_checked(uuid, xid8, date, text) to graphboard_server;

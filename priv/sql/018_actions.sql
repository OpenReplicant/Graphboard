-- What may be done about a thing. An action is of a kind of thing and is said once; a board turns on those it wants, and says who has to ask. What
-- was proposed and what was decided is kept in `act`, with who, when and why. What an action does is done with the rights of whoever says yes.
set search_path = graphboard, public;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Action', 'thing', 'common', 0.5, 'http://www.w3.org/ns/prov#Activity', 'something that somebody did, or decided to do');

create table action (
  name text primary key check (name ~ '^[a-z0-9][a-z0-9 _.-]{0,59}$'),
  type text not null references term on update cascade,                -- for things of this kind,
  fits jsonb not null default '{}', unless jsonb not null default '{}', -- that have, or have not, one of these values
  about text not null check (length(about) between 1 and 500),         -- what it is for, for people and for a model that chooses
  inputs jsonb not null default '[]', does jsonb not null default '[]', -- `Graphboard.Action` says what these hold
  created_at timestamptz not null default now()
);
create table board_action (
  board uuid not null references board on delete cascade,
  action text not null references action on update cascade on delete cascade,
  ask text not null default 'agents' check (ask in ('agents', 'everyone')),  -- whose doing waits for the yes of a person; of `everyone`, of another
  propose text not null default 'write' check (propose in ('read', 'write')), -- the least that one who proposes it may do on the board
  primary key (board, action)
);
create table act (
  id uuid primary key default gen_random_uuid(),
  board uuid not null references board on delete cascade,
  action text not null references action on update cascade,
  node uuid not null references node on delete cascade,  -- the thing it is about: with it, this goes too
  target text[] not null check (cardinality(target) = 2), name text not null, -- what it was done to (a Discrepancy is gone once it is put right)
  inputs jsonb not null, proposed jsonb,                  -- as it was done, and as it was proposed when that is not the same
  state text not null check (state in ('proposed', 'done', 'dismissed')),
  by uuid references principal on delete set null, at timestamptz not null default clock_timestamp(),
  decided_by uuid references principal on delete set null, decided_at timestamptz, why text check (length(why) <= 1000)
);
create index on act (board, at desc);
create index on act (node);
-- the same is not proposed twice
create unique index act_waits on act (board, action, target) where state = 'proposed';

alter table action enable row level security;
create policy read on action for select using (true);
create policy manage on action for all using (is_admin()) with check (is_admin());
alter table board_action enable row level security;
create policy read on board_action for select using (board in (select may(1)));
create policy manage on board_action for all using (board in (select may(3))) with check (board in (select may(3)));
alter table act enable row level security;
create policy read on act for select using (board in (select may(1)));
grant select, insert, update on action to graphboard_app;
grant select, insert, update, delete on board_action to graphboard_app;
-- written only by the two functions below, so that nobody says yes for another
grant select on act to graphboard_app;

-- Something is to be done: `done` at once by who may, else `proposed`. The caller does what the action does in the same transaction
create function act_new(on_board uuid, of_action text, lasting uuid, target text[], called text, given jsonb, only_propose boolean) returns setof act
  language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare mine int; rules board_action; waits boolean; begin
  select l.rank into mine from level(me()) l where l.board = on_board;
  if mine is null then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into rules from board_action b where b.board = on_board and b.action = of_action;
  if not found then raise exception 'this board has not turned on the action "%"', of_action; end if;
  if not exists (select from node n where n.id = lasting and n.board = on_board) then raise exception 'the thing is not on this board'; end if;
  waits := only_propose or rules.ask = 'everyone' or coalesce((select kind from principal where id = me()), '') <> 'person';
  if mine < (case when waits and rules.propose = 'read' then 1 else 2 end) then raise exception 'not allowed' using errcode = '42501'; end if;
  if waits and (select count(*) from act a where a.board = on_board and a.by = me() and a.state = 'proposed') >= 200 then
    raise exception 'you have 200 proposals on this board that wait for an answer'; end if;
  if exists (select from act a where a.board = on_board and a.action = of_action and a.target = act_new.target and a.state = 'proposed') then
    raise exception 'that is proposed already, and waits for an answer'; end if;
  return query insert into act (board, action, node, target, name, inputs, state, by)
    values (on_board, of_action, lasting, target, called, given, case when waits then 'proposed' else 'done' end, me()) returning *;
end $$;

-- A person says yes or no to what is proposed; whoever proposed it may take it back. Nothing comes back when it is not there, or not theirs to see
create function act_decide(which uuid, yes boolean, given jsonb, because text) returns setof act
  language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare a act; mine int; own boolean; rules board_action; begin
  select l.rank into mine from act x join level(me()) l on l.board = x.board where x.id = which;
  if mine is null then return; end if;
  select * into a from act where id = which for update;
  own := exists (select from act x where x.id = which and x.by = me());
  if a.state <> 'proposed' then raise exception 'that is % already', a.state; end if;
  if not (own and not yes) then
    if mine < 2 or coalesce((select kind from principal where id = me()), '') <> 'person' then
      raise exception 'not allowed' using errcode = '42501'; end if;
  end if;
  if yes then
    select * into rules from board_action b where b.board = a.board and b.action = a.action;
    if not found then raise exception 'this board has turned off the action "%"', a.action; end if;
    if rules.ask = 'everyone' and own then raise exception 'somebody else has to say yes to this'; end if;
  end if;
  return query update act set state = case when yes then 'done' else 'dismissed' end, decided_by = me(), decided_at = clock_timestamp(), why = because,
      proposed = case when yes and given is distinct from a.inputs then a.inputs end, inputs = case when yes then given else a.inputs end
    where id = which returning *;
end $$;
revoke execute on function act_new(uuid, text, uuid, text[], text, jsonb, boolean), act_decide(uuid, boolean, jsonb, text) from public;
grant execute on function act_new(uuid, text, uuid, text[], text, jsonb, boolean), act_decide(uuid, boolean, jsonb, text) to graphboard_app;

insert into action (name, type, about, inputs, does) values
  ('expect it later', 'Discrepancy', 'Somebody has said when it will be so, such as a customer who names the day of the payment. It is not late until that day has passed.',
   '[{"name": "day", "kind": "day", "least": "today", "about": "the day that was named"},
     {"name": "reason", "kind": "text", "required": false, "about": "who said so, and where"}]',
   '[{"set": "expected by: {thing.expectation}", "to": "{day}", "on": "about"}]'),
  ('draft a follow-up', 'Discrepancy', 'A short message to whoever can put it right. Nothing is sent: a yes says that the words are good.',
   '[{"name": "to", "kind": "text", "about": "who it goes to, with the address when it is known"},
     {"name": "subject", "kind": "text", "required": false, "about": "of a mail"},
     {"name": "text", "kind": "text", "about": "the message, short and plain, with nothing in it of anybody else"}]', '[]');

-- `expected by: ` and the name of an expectation is a property like any other, so it has a longer name than others had
alter table observation drop constraint observation_property_check;
alter table observation add constraint observation_property_check check (length(property) between 1 and 120);

-- How each thing stands. With `start` and `done`, that it is done in so many days: `met`, `met_late`, `waiting` or `late`. With `done` alone, that it
-- is so at any time: `met` or `missing`. With `start` alone, that it comes again in so many days, the last one counts: `waiting` or `late`. Then there is
-- `undated`, when there is no day to begin from, and `unreadable`, when a day is not understood (`bad`), which is told and never taken for late.
-- Only what is on the board of the expectation counts, links too: who may not write there must not be able to say that something is done. A
-- `Discrepancy` is never counted, since then one would be the cause of the next.
-- A thing whose `expected by: NAME` is a later day (`later`) is waited for until then: it is `waiting`, and `due` is that day. Whether it was done in
-- time is still told by the first one, `first_due`.
-- `start` and `done` are each one of
--   {"property": "Paid on"}                       the day in it; when there is no `start`, any value
--   {"property": "Status", "is": ["paid"]}        that it is one of these (only `done`)
--   {"link": "refers_to", "way": "in", "part_of": ["Table", KEY], "property": "Date"}   that such a thing is linked to it, on that day
drop function expected(uuid, date);
create function expected(of uuid, today date) returns table (node uuid, type text, key text, name text, state text, started date, due date,
    done_on date, alike text, bad text, first_due date)
  language sql stable set search_path = graphboard, pg_temp as $$
  with x as (select * from expectation where id = of),
  -- what is known of each: what was last observed, and what it says of itself
  known as (
    select n.id, n.type, n.key, n.name, told(n.props, (select jsonb_object_agg(s.property, s.value) from (
             select distinct on (v.property) v.property, v.value from observation v where v.node = n.id and v.board = x.board
              order by v.property, v.at desc, v.id desc) s)) as props
      from x join node n on n.board = x.board and n.type = x.type and n.type <> 'Discrepancy' and (x.key is null or n.key = x.key) and n.status <> 'retired'
     where x.part_of is null or exists (select from edge e join node w on w.id = e.target where e.source = n.id and e.relation = 'part_of'
                                           and e.board = x.board and e.status <> 'retired' and w.board = x.board and w.type = x.part_of[1] and w.key = x.part_of[2])),
  things as (select k.*, said(k.props, x.alike) as alike, day(said(k.props, 'expected by: ' || x.name), x.day_order) as later from x, known k where has_all(k.props, x.fits) and not has_one(k.props, x.unless)),
  parts as (select 'start' as part, start as what from x where start is not null union all select 'done', done from x where done is not null),
  -- each thing, with what it says for each part, and again for each that is linked to it. They are put together by grouping and not by a join, which
  -- is slow for some thousands that were added a moment ago, of which Postgres has no statistics yet
  words as (
    select t.id, t.type, t.key, t.name, t.alike, t.later, p.part, p.what, case when not p.what ? 'link' then said(t.props, p.what ->> 'property') end as v
      from things t, parts p
    union all
    select t.id, t.type, t.key, t.name, t.alike, t.later, p.part, p.what, case when p.what ? 'property' then said(told(o.props, (
             select jsonb_build_object(v.property, v.value) from observation v where v.node = o.id and v.board = x.board
                and v.property = p.what ->> 'property' order by v.at desc, v.id desc limit 1)), p.what ->> 'property') else '' end
      from x, parts p, things t join edge e on t.id in (e.source, e.target) join node o on o.id in (e.source, e.target) and o.id <> t.id
     where e.relation = p.what ->> 'link' and e.board = x.board and e.status <> 'retired'
       and o.board = x.board and o.type <> 'Discrepancy' and o.status <> 'retired'
       and case p.what ->> 'way' when 'out' then e.source = t.id else e.target = t.id end
       and (not p.what ? 'part_of' or exists (select from edge b join node w on w.id = b.target where b.source = o.id and b.relation = 'part_of'
                                                and b.board = x.board and b.status <> 'retired' and w.board = x.board
                                                and w.type = p.what -> 'part_of' ->> 0 and w.key = p.what -> 'part_of' ->> 1))),
  read as (
    select w.*, x.start is not null and not w.what ? 'is' and v <> '' as dated, day(v, x.day_order) as on_day,
           exists (select from jsonb_array_elements_text(w.what -> 'is') i where lower(i) = lower(v)) as one_of
      from words w, x),
  o as (
    select id, type, key, name, alike, later,
           max(on_day) filter (where part = 'start') as started,
           min(v) filter (where part = 'start' and on_day is null) as bad_start,
           min(on_day) filter (where part = 'done' and dated) as done_on,
           coalesce(bool_or(case when what ? 'is' then one_of when dated then on_day is not null else true end)
             filter (where part = 'done' and v is not null), false) as is_done,
           min(v) filter (where part = 'done' and dated and on_day is null) as bad
      from read group by 1, 2, 3, 4, 5, 6)
  select o.id, o.type, o.key, o.name,
         case when x.start is null then case when is_done then 'met' when today <= later then 'waiting' else 'missing' end
              when started is null then case when bad_start is null then 'undated' else 'unreadable' end
              when is_done and done_on > started + x.days then 'met_late'
              when is_done then 'met'
              when bad is not null then 'unreadable'
              when today <= greatest(started + x.days, later) then 'waiting'
              -- of several days the last one counts, and that may be the one that is not understood
              when bad_start is not null then 'unreadable' else 'late' end,
         started, greatest(started + x.days, later), done_on, o.alike, coalesce(bad, bad_start), started + x.days
    from o, x $$;

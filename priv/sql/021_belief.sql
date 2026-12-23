-- Who said what, how far each is trusted, and what is believed when they do not agree. What is believed becomes an observation, so all that reads
-- what is so now goes on as before. Belief never says who may read or write, and nothing that was said is written over.
set search_path = graphboard, public;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Question', 'thing', 'common', 0.5, 'https://schema.org/Question', 'something to find out: what the answer may be, and what it is about');

create table statement (
  id bigint generated always as identity primary key,
  board uuid not null references board on delete cascade,
  node uuid not null references node on delete cascade,
  property text not null check (length(property) between 1 and 120),
  value text not null check (length(value) <= 200),
  source uuid references node on delete cascade,   -- who or what says so, when that is a thing here: a person, a paper
  by uuid default me(),                            -- who told it here
  said_by uuid generated always as (coalesce(source, by)) stored,
  evidence text check (length(evidence) <= 500),   -- where it is from: what has the same is a copy, and counts once
  sure real not null default 1 check (sure > 0 and sure <= 1), -- how sure whoever says it is: less than 1 for a guess
  at timestamptz not null default clock_timestamp(),           -- when it was said
  recorded_at timestamptz not null default clock_timestamp(),  -- when it was known here
  ended_at timestamptz                                         -- taken back
);
create index on statement (node, property);
create index on statement (board, said_by);

-- how a board settles what does not agree. A board without one has the values given here
create table belief_rule (
  board uuid primary key references board on delete cascade,
  resolve text not null default 'newest' check (resolve in ('newest', 'trusted', 'weighed')),
  margin real not null default 0.1 check (margin between 0 and 1),    -- ahead by less than this is not settled
  trust real not null default 0.8 check (trust > 0 and trust < 1),    -- in whom nothing is known of
  weight real not null default 2 check (weight > 0),                  -- as many verdicts as the trust one begins with counts for
  half_life real check (half_life > 0)                                -- in so many days what was said counts half; null: always the same
);
-- the trust one begins with, in a thing or in who has a key
create table trust (
  board uuid not null references board on delete cascade, who uuid not null,
  trust real not null check (trust > 0 and trust < 1),
  primary key (board, who)
);
-- whether a statement was right, once somebody answered. Never from what is believed: that would only prove itself
create table verdict (
  statement bigint primary key references statement on delete cascade,
  said_by uuid not null,                           -- as in the statement, so that a source's record is read at once
  board uuid not null references board on delete cascade,
  held boolean not null, by uuid default me(), at timestamptz not null default clock_timestamp()
);

create index on verdict (board, said_by);

do $$ declare t text; begin
  foreach t in array array['statement', 'belief_rule', 'trust', 'verdict'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy read on %I for select using (board in (select may(1)))', t);
  end loop;
  foreach t in array array['belief_rule', 'trust'] loop
    execute format('create policy manage on %I for all using (board in (select may(3))) with check (board in (select may(3)))', t);
    execute format('grant select, insert, update, delete on %I to graphboard_app', t);
  end loop;
end $$;
create policy say on statement for insert with check (board in (select may(2)) and by = me()
  and exists (select from node n where n.id = node and n.board = statement.board)
  and (source is null or exists (select from node n where n.id = source and n.board = statement.board)));
create policy take_back on statement for update using (board in (select may(2))) with check (board in (select may(2)));
grant select, insert (board, node, property, value, source, evidence, sure, at), update (ended_at) on statement to graphboard_app;
create policy judge on verdict for insert with check (board in (select may(2)) and by = me()
  and exists (select from statement s where s.id = statement and s.board = verdict.board and s.said_by = verdict.said_by));
create policy judge_again on verdict for update using (board in (select may(2))) with check (board in (select may(2)) and by = me());
grant select, insert (statement, said_by, board, held), update (held, by, at) on verdict to graphboard_app;

-- the trust that one began with, moved by how often what they said was right
create function trusted(on_board uuid, whom uuid) returns double precision language sql stable set search_path = graphboard, pg_temp as $$
  select (coalesce((select t.trust from trust t where t.board = on_board and t.who = whom), r.trust, 0.8) * coalesce(r.weight, 2) + v.held)
         / (coalesce(r.weight, 2) + v.n)
    from (select count(*) as n, count(*) filter (where v.held) as held from verdict v where v.board = on_board and v.said_by = whom) v left join belief_rule r on r.board = on_board $$;

-- What is believed of one property of a thing: each value that somebody states, with how far it is believed (`p`), the best first. With `known` and
-- `valid`: as it was known then, of what was so then. Of each source the last word counts. What somebody did or answered ends all that was said before.
-- A statement counts as much as its source is trusted (and who told it, when that was set), as it was sure, and as it is recent. The statements for one
-- value and those against it are put together by Dempster's rule: one alone is believed as far as it is trusted; two agree to more; those that do not
-- agree take from each other, and what is left is that nobody is right.
create function believed(thing uuid, on_board uuid, of_property text, known timestamptz default null, valid timestamptz default null)
  returns table (value text, p double precision, best double precision, statements bigint[], at timestamptz, wins boolean, disputed boolean)
  language sql stable set search_path = graphboard, pg_temp as $$
  with t as (select coalesce(known, clock_timestamp()) as known, coalesce(valid, clock_timestamp()) as valid),
  r as (select coalesce(b.resolve, 'newest') as resolve, coalesce(b.margin, 0.1) as margin, b.half_life from t left join belief_rule b on b.board = on_board),
  last as (
    select distinct on (s.said_by) s.* from statement s, t where s.node = thing and s.board = on_board and s.property = of_property
       and s.recorded_at <= t.known and (s.ended_at is null or s.ended_at > t.known) and s.at <= t.valid
       and s.at > coalesce((select max(o.at) from observation o where o.node = thing and o.board = on_board and o.property = of_property and o.acted
                               and o.at <= least(t.known, t.valid)), '-infinity')
     order by s.said_by, s.at desc, s.id desc),
  w as (
    select l.*, lower(btrim(l.value)) as same, least(0.99, greatest(0.001, l.sure * trusted(on_board, l.said_by)
             * case when l.source is null then 1 else coalesce((select x.trust from trust x where x.board = on_board and x.who = l.by), 1) end
             * case when r.half_life is null then 1 else 0.5 ^ least(1000, extract(epoch from t.valid - l.at) / 86400 / r.half_life) end)) as p
      from last l, r, t),
  once as (select distinct on (same, coalesce(evidence, id::text)) same, w.p from w order by same, coalesce(evidence, id::text), w.p desc),
  odds as (select same, exp(-sum(ln(1 - o.p))) - 1 as o from once o group by same),
  v as (
    select w.same, (array_agg(w.value order by w.at desc, w.id desc))[1] as value, max(w.p) as best, array_agg(w.id order by w.p desc, w.id) as ids, max(w.at) as at,
           max(w.id) as id from w group by w.same),
  b as (
    select v.*, o.o / (1 + sum(o.o) over ()) as p,
           case r.resolve when 'trusted' then v.best when 'weighed' then o.o / (1 + sum(o.o) over ()) else 0 end as score, r.resolve, r.margin
      from v join odds o using (same), r),
  ranked as (select b.*, row_number() over ahead as n, score - lead(score) over ahead as lead from b window ahead as (order by score desc, b.at desc, b.id desc))
  select ranked.value, ranked.p, ranked.best, ids, ranked.at, n = 1,
         resolve <> 'newest' and coalesce((select x.lead < x.margin from ranked x where x.n = 1), false)
    from ranked order by n $$;

insert into action (name, type, unless, about, inputs, does) values
  ('answer it', 'Question', '{"state": ["answered"]}', 'Somebody knows the answer, or found it out. It is taken as so, and each source that had said so, or something else, is trusted more or less from then on.',
   '[{"name": "answer", "kind": "text", "about": "the answer alone, as short as a value: at most 200 characters"},
     {"name": "reason", "kind": "text", "required": false, "about": "how that is known"}]',
   '[{"set": "answer", "to": "{answer}"}]');

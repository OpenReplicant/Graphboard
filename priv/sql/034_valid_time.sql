-- When something was so, apart from when it was said (`at`) and when it was known here (`recorded_at`): of a statement and of a link. Both ends may be
-- open. A statement without them is so from when it was said, as before; one that only says until when was so before that.
set search_path = graphboard, public;

alter table statement add valid_from timestamptz, add valid_to timestamptz, add constraint valid_some_time check (valid_from < valid_to);
alter table edge add valid_from timestamptz, add valid_to timestamptz, add constraint valid_some_time check (valid_from < valid_to);
grant insert (valid_from, valid_to) on statement to graphboard_app;

create function starts(s statement) returns timestamptz language sql immutable
  as $$ select coalesce(s.valid_from, case when s.valid_to is null then s.at else '-infinity' end) $$;

-- As in 021_belief.sql, by when it was so. A word counts from when it was said, or from when it is so if that is later: "from March I live in York"
-- outlives what was said of today in between. Who says again, with a time, what they said before has said better when: "in Leeds, until October".
create or replace function believed(thing uuid, on_board uuid, of_property text, known timestamptz default null, valid timestamptz default null)
  returns table (value text, p double precision, best double precision, statements bigint[], at timestamptz, wins boolean, disputed boolean)
  language sql stable set search_path = graphboard, pg_temp as $$
  with t as (select coalesce(known, clock_timestamp()) as known, coalesce(valid, clock_timestamp()) as valid),
  r as (select coalesce(b.resolve, 'newest') as resolve, coalesce(b.margin, 0.1) as margin, b.half_life from t left join belief_rule b on b.board = on_board),
  told as (
    select s.*, starts(s), greatest(s.at, s.valid_from) as word from statement s, t where s.node = thing and s.board = on_board and s.property = of_property
       and s.recorded_at <= t.known and (s.ended_at is null or s.ended_at > t.known)),
  last as (
    select distinct on (s.said_by) s.* from told s, t where s.starts <= t.valid and (s.valid_to is null or s.valid_to > t.valid)
       and not exists (select from told l where l.said_by = s.said_by and lower(btrim(l.value)) = lower(btrim(s.value)) and (l.at, l.id) > (s.at, s.id)
                          and (l.valid_from is not null or l.valid_to is not null)
                          and l.starts < coalesce(s.valid_to, 'infinity') and s.starts < coalesce(l.valid_to, 'infinity'))
       and s.word > coalesce((select max(o.at) from observation o where o.node = thing and o.board = on_board and o.property = of_property and o.acted
                               and o.at <= least(t.known, t.valid)), '-infinity')
     order by s.said_by, s.word desc, s.starts desc, s.id desc),
  w as (
    select l.*, lower(btrim(l.value)) as same, least(0.99, greatest(0.001, l.sure * trusted(on_board, l.said_by)
             * case when l.source is null then 1 else coalesce((select x.trust from trust x where x.board = on_board and x.who = l.by), 1) end
             * case when r.half_life is null then 1 else 0.5 ^ least(1000, greatest(0, extract(epoch from t.valid - l.at)) / 86400 / r.half_life) end)) as p
      from last l, r, t),
  once as (select distinct on (same, coalesce(evidence, id::text)) same, w.p from w order by same, coalesce(evidence, id::text), w.p desc),
  odds as (select same, exp(-sum(ln(1 - o.p))) - 1 as o from once o group by same),
  v as (
    select w.same, (array_agg(w.value order by w.word desc, w.id desc))[1] as value, max(w.p) as best, array_agg(w.id order by w.p desc, w.id) as ids, max(w.word) as at,
           max(w.id) as id from w group by w.same),
  b as (
    select v.*, o.o / (1 + sum(o.o) over ()) as p,
           case r.resolve when 'trusted' then v.best when 'weighed' then o.o / (1 + sum(o.o) over ()) else 0 end as score, r.resolve, r.margin
      from v join odds o using (same), r),
  ranked as (select b.*, row_number() over ahead as n, score - lead(score) over ahead as lead from b window ahead as (order by score desc, b.at desc, b.id desc))
  select ranked.value, ranked.p, ranked.best, ids, ranked.at, n = 1,
         resolve <> 'newest' and coalesce((select x.lead < x.margin from ranked x where x.n = 1), false)
    from ranked order by n $$;

-- What was told of a time that was still to come, and that has come since: the server settles it then (`Graphboard.Belief.turned/1`)
create function belief_turned(since timestamptz) returns table (board uuid, by uuid, things jsonb)
  language sql stable security definer set search_path = graphboard, public, pg_temp as $$
  select s.board, s.by, jsonb_agg(distinct jsonb_build_object('node', s.node, 'property', s.property))
    from statement s cross join lateral (values (s.valid_from), (s.valid_to)) v(at)
   where s.ended_at is null and s.by is not null and v.at > s.recorded_at and v.at > since and v.at <= clock_timestamp()
   group by 1, 2 $$;
revoke execute on function belief_turned(timestamptz) from public;
grant execute on function belief_turned(timestamptz) to graphboard_server;
create index on statement (valid_from) where valid_from is not null;
create index on statement (valid_to) where valid_to is not null;

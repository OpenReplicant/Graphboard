-- What the step `extract` finds in texts (`lib/graphboard/step/extract.ex`): the passages that it has read, and a link for two things that may be one.
set search_path = graphboard, public;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('is_like', 'link', 'common', 0.4, 'http://umbel.org/umbel#isLike', 'may be the same as, going by what they are called');

-- Each time that a passage was read, with or without a model, so that none is paid for twice and a day has a bound. A row is there before the
-- model is asked, with the most that it may take, so what was broken off counts too; and it stays when the passage goes.
create table reading (
  id bigint generated always as identity primary key,
  passage uuid references passage on delete set null,
  board uuid references board on delete set null,
  by uuid default me() references principal on delete set null,
  at timestamptz not null default clock_timestamp(),
  model text not null default '', -- none: by the signs in the text alone
  tokens int not null default 0 check (tokens >= 0),
  done boolean not null default false,
  why text -- the model could not do it, and this is what it or its server said
);
create index on reading (passage);
create index on reading (board);
create index on reading (at) where tokens > 0;
alter table reading enable row level security;
create policy read on reading for select using (by = me());
create policy add on reading for insert
  with check (by = me() and board in (select may(2)) and exists (select from passage p where p.id = reading.passage and p.board = reading.board));
create policy change on reading for update using (by = me()) with check (by = me());
-- one that came to nothing and cost nothing
create policy remove on reading for delete using (by = me() and not done and tokens = 0);
grant select, delete, insert (passage, board, model, tokens, done, why), update (tokens, done, why) on reading to graphboard_app;

-- the tokens of all such steps since midnight, UTC; for the server, which runs them
create function tokens_today() returns bigint language sql stable security definer set search_path = graphboard, public, pg_temp as $$
  select coalesce(sum(tokens), 0) from reading where tokens > 0 and at >= date_trunc('day', now(), 'UTC') $$;
revoke execute on function tokens_today() from public;
grant execute on function tokens_today() to graphboard_server;

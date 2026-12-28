-- Every vector says which model made it, and only vectors of one model are ever compared: those of two mean nothing beside each other, also when they
-- are of the same size. A passage or a thing may have vectors of several models, and a thing several of one: of its words, of a sound of it, of pictures.
set search_path = graphboard, public;

create table embedding_model (
  name text primary key check (name ~ '^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,99}$'),
  size int not null check (size between 1 and 4000),
  unique (name, size)
);

create table embedding (
  id bigint generated always as identity primary key,
  board uuid not null references board on delete cascade,
  passage uuid references passage on delete cascade,
  node uuid references node on delete cascade,
  kind text not null default 'text' check (kind in ('text', 'sound', 'picture', 'video')),
  part text not null default '' check (length(part) <= 500), -- which of several: the address of a clip or a picture
  model text not null,
  size int not null generated always as (vector_dims(vector)) stored,
  vector halfvec not null,
  at timestamptz not null default now(),
  check (num_nonnulls(passage, node) = 1),
  foreign key (model, size) references embedding_model (name, size) -- no vector of another size under a model's name
);
create unique index on embedding (passage, model, kind, part) where passage is not null;
create unique index on embedding (node, model, kind, part) where node is not null;
create index on embedding (board);

-- A model as it is first used, with an index of its own for passages and one for things. Their conditions have the name in them: Postgres uses an index
-- only for a query that names the same model
create function embedding_model(called text, numbers int) returns void language plpgsql security definer set search_path = graphboard, public as $$
declare what text; begin
  if exists (select from embedding_model m where m.name = called) then return; end if;
  if not exists (select from may(2)) then raise exception 'not allowed' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtext('graphboard.embedding_model'));
  if exists (select from embedding_model m where m.name = called) then return; end if;
  if (select count(*) from embedding_model) >= 50 then raise exception 'there are 50 models already'; end if;
  insert into embedding_model values (called, numbers);
  foreach what in array array['passage', 'node'] loop
    execute format('create index %I on embedding using hnsw ((vector::halfvec(%s)) halfvec_cosine_ops) where model = %L and %I is not null',
      'embedding_' || what || '_' || left(md5(called), 12), numbers, called, what);
  end loop;
end $$;

alter table embedding enable row level security;
create policy read on embedding for select using (board in (select may(1)));
create policy add on embedding for insert with check (board in (select may(2)));
create policy change on embedding for update using (board in (select may(2))) with check (board in (select may(2)));
create policy remove on embedding for delete using (board in (select may(2)));
grant select, insert, update, delete on embedding to graphboard_app;
grant select on embedding_model to graphboard_app;

-- What there was did not say its model: it is taken to be the one that is the default. Who had set another starts the step `embed` again
do $$ begin
  if exists (select from passage where embedding is not null) then
    insert into embedding_model values ('qwen3-embedding-0.6b', 1024);
    insert into embedding (board, passage, model, vector) select board, id, 'qwen3-embedding-0.6b', embedding::halfvec from passage where embedding is not null;
    create index embedding_passage_f00 on embedding using hnsw ((vector::halfvec(1024)) halfvec_cosine_ops)
      where model = 'qwen3-embedding-0.6b' and passage is not null;
    create index embedding_node_f00 on embedding using hnsw ((vector::halfvec(1024)) halfvec_cosine_ops)
      where model = 'qwen3-embedding-0.6b' and node is not null;
  end if;
end $$;
alter table passage drop column embedding;

-- What is forgotten is forgotten in the change log too. Of a thing, link or document that was removed it keeps that it was there, of
-- which kind, when it changed and by whom, so that a reader is told of the removal; not its name, title, properties or address.
set search_path = graphboard, public;
create index on change (id);

create or replace function record_change() returns trigger language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare r record; begin
  r := case when tg_op = 'DELETE' then old else new end;
  -- the board itself is being removed
  if tg_op = 'DELETE' and not exists (select from board where id = r.board) then return null; end if;
  if tg_op = 'UPDATE' and to_jsonb(old) - 'updated_at' = to_jsonb(new) - 'updated_at' then return null; end if;
  if tg_op = 'DELETE' then update change set data = kind_only(data) where id = old.id; end if;
  insert into change (board, op, what, id, by, data) values (r.board,
    case tg_op when 'INSERT' then 'added' when 'UPDATE' then 'changed' else 'removed' end, tg_table_name, r.id, me(),
    case tg_op when 'DELETE' then kind_only(to_jsonb(old)) else to_jsonb(r) - 'words' - 'embedding' - 'text' - 'board' end);
  return null;
end $$;

create function kind_only(data jsonb) returns jsonb language sql immutable as
  $$ select coalesce(jsonb_object_agg(key, value), '{}') from jsonb_each(data) where key in ('type', 'relation') $$;

-- what was forgotten before
update change set data = kind_only(data) where id in (select id from change where op = 'removed');

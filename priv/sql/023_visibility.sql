-- For whom a board is, in a word of the owner's choosing: `private` unless a person says otherwise. It gives nobody access (that is `access`); a
-- program that passes on what it reads asks for the boards of the words it may pass on, and is given nothing of the others.
set search_path = graphboard, public;

alter table board add column visibility text not null default 'private'
  constraint board_visibility check (visibility ~ '^[a-z0-9]([a-z0-9 _-]{0,38}[a-z0-9])?$');

-- an agent has boards of its own, and could otherwise open one
create function visibility_by_person() returns trigger language plpgsql security definer set search_path = graphboard, public, pg_temp as $$ begin
  if new.visibility is distinct from (case tg_op when 'UPDATE' then old.visibility else 'private' end)
      and me() is not null and coalesce((select kind from principal where id = me()), '') <> 'person' then
    raise exception 'only a person says for whom a board is' using errcode = '42501'; end if;
  return new;
end $$;
create trigger visibility_by_person before insert or update on board for each row execute function visibility_by_person();

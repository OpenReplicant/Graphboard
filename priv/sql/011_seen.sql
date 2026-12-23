-- What a document is about must be seen by whoever writes it, as the ends of a link must. With a document
-- without words the id of a thing that one may not see was taken, which told that it is there, and the change log told when it went.
set search_path = graphboard, public;
create or replace function ends_seen() returns trigger language plpgsql set search_path = graphboard, public, pg_temp as $$ declare ok boolean; begin
  case tg_table_name
    when 'edge' then
      ok := exists (select from node where id = new.source) and exists (select from node where id = new.target);
    when 'mention' then
      ok := exists (select from node where id = new.node)
            and exists (select from passage where id = new.passage and board = new.board);
    when 'passage' then
      ok := exists (select from document where id = new.document and board = new.board);
    when 'document' then
      ok := new.about is null or exists (select from node where id = new.about);
  end case;
  if not ok then raise exception 'what this % joins is not there', tg_table_name using errcode = '23503'; end if;
  return new;
end $$;
create trigger ends_seen before insert or update of about on document for each row execute function ends_seen();

-- these run by themselves; a table of one's own with them as its triggers would write what one likes to the change log of any board
revoke execute on function record_change(), kind_only(jsonb) from public;

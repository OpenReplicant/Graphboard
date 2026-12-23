-- Each time pgGraph's index is made it writes new files, some megabytes for twenty thousand things, and leaves the old ones, so whoever
-- changed one small thing every few seconds filled the disk. pgGraph removes what nothing reads any more for somebody who may create in
-- its schema, and reads its own tables for that as whoever runs the function. The server may do it by itself only: as
-- graphboard_app, for a principal, it is refused.
grant create on schema graph to graphboard_server;
create function graphboard.index_tidied() returns int language sql security definer set search_path = pg_catalog, pg_temp as
  $$ select deleted_files from graph.projection_gc() $$;
revoke execute on function graphboard.index_tidied() from public;
grant execute on function graphboard.index_tidied() to graphboard_server;

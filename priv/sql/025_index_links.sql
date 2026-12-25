-- After a restore the table of things can have the number it had before, by chance, while the table of links does not. So both are looked at,
-- else pgGraph refuses to make its index.
create or replace function graphboard.index_registered() returns boolean language plpgsql set search_path = graphboard, public, pg_temp as $$ begin
  execute format('alter database %I set graph.sync_mode = %L', current_database(), 'manual');
  perform set_config('graph.sync_mode', 'manual', false);
  if (select count(*) from graph._registered_tables where table_oid = 'graphboard.node'::regclass) = 1 and
     (select count(*) from graph._registered_edges
       where from_table_oid = 'graphboard.edge'::regclass and to_table_oid = 'graphboard.node'::regclass) = 1 then return false; end if;
  perform graph.reset(true);
  perform graph.add_table('graphboard.node'::regclass, 'id', array['name', 'type', 'key', 'status']);
  perform graph.add_edge('graphboard.edge'::regclass, 'source', 'graphboard.node'::regclass, 'target', 'edge', false, null, 'relation');
  perform graph.grant_graph('default', 'graphboard_server', 'build');
  return true;
end $$;

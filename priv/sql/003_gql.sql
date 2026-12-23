-- pgGraph's index over the same tables, for `gql`. It is made again after changes (Graphboard.Index), not by triggers:
-- those would need rights on pgGraph's own tables for everyone who writes. Everything else reads the tables, which are always current.
do $$ begin execute format('alter database %I set graph.sync_mode = %L', current_database(), 'manual'); end $$;
set graph.sync_mode = 'manual';
select graph.add_table('graphboard.node'::regclass, 'id', array['name', 'type', 'key', 'status']);
select graph.add_edge('graphboard.edge'::regclass, 'source', 'graphboard.node'::regclass, 'target', 'edge', false, null, 'relation');
grant usage on schema graph to graphboard_app;

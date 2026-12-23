-- A link is of its board, so two boards may each have the same one. When only one could, whoever may read two things could keep
-- everybody else from linking them, and could tell from being refused that somebody had, on a board they do not see.
alter table graphboard.edge drop constraint edge_source_relation_target_key;
alter table graphboard.edge add unique (source, relation, target, board);

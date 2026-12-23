-- Properties are an object: anything else there made the views and the page of everybody who came near that thing fail.
update graphboard.node set props = '{}' where jsonb_typeof(props) <> 'object';
update graphboard.edge set props = '{}' where jsonb_typeof(props) <> 'object';
alter table graphboard.node add constraint props_are_an_object check (jsonb_typeof(props) = 'object');
alter table graphboard.edge add constraint props_are_an_object check (jsonb_typeof(props) = 'object');

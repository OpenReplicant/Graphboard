-- A list of what is to be done: iCalendar's to-do (VTODO, RFC 5545), with its four states. An agent proposes one, and a person says yes, as with any action.
-- One that is not done by its day is found by an expectation, which a board says for itself (docs/spec.md).
set search_path = graphboard, public;

insert into vocabulary values ('tasks', 'http://www.w3.org/2002/12/cal/ical#', 'what is to be done, by whom and by when');
insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Todo', 'thing', 'tasks', 0.5, 'http://www.w3.org/2002/12/cal/ical#Vtodo',
   'something to be done; `Status` is needs action, in process, completed or cancelled, `Due` its day, and `Assigned to` who does it');

insert into action (name, type, many, about, inputs, does) values
  ('add a to-do', 'Project', true, 'Something that has to be done for this project and is not on its list yet. One thing each, which can be told to be done or not.',
   '[{"name": "what", "kind": "text", "most": 120, "about": "what is to be done, beginning with a verb, such as: merge the pull request about the map"},
     {"name": "due", "kind": "day", "required": false, "least": "today", "about": "by when, only if somebody named a day"},
     {"name": "who", "kind": "text", "most": 60, "required": false, "about": "who does it, if that is known"},
     {"name": "why", "kind": "text", "most": 500, "required": false, "about": "what it is for, or where it came from"}]',
   '[{"add": {"nodes": [{"type": "Todo", "key": "{thing.key}: {what}", "name": "{what}",
                         "props": {"Status": "needs action", "Due": "{due}", "Assigned to": "{who}", "Why": "{why}"}}],
              "edges": [{"source": ["Todo", "{thing.key}: {what}"], "relation": "part_of", "target": ["Project", "{thing.key}"]}]}}]'),
  ('say how it stands', 'Todo', true, 'It was begun, is done, or is not to be done after all; or it is to be done again.',
   '[{"name": "status", "kind": "choice", "choices": ["needs action", "in process", "completed", "cancelled"], "about": "how it stands now"},
     {"name": "note", "kind": "text", "most": 500, "required": false, "about": "how that is known, such as the pull request that did it"}]',
   '[{"set": "Status", "to": "{status}"}]'),
  ('change its day', 'Todo', true, 'It is to be done by another day.',
   '[{"name": "due", "kind": "day", "least": "today", "about": "the day by which it is to be done"},
     {"name": "why", "kind": "text", "most": 500, "required": false, "about": "why, or who said so"}]',
   '[{"set": "Due", "to": "{due}"}]'),
  ('assign it', 'Todo', true, 'Somebody else does it from now on, a person or an agent.',
   '[{"name": "who", "kind": "text", "most": 60, "about": "who does it"}]',
   '[{"set": "Assigned to", "to": "{who}"}]');

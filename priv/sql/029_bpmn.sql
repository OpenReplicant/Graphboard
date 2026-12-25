-- A process in BPMN 2.0 (`lib/graphboard/source/bpmn.ex`), by BPMN's own names. A name that another vocabulary has taken before stays
-- that one's kind.
set search_path = graphboard, public;

-- `taken_at`: from a published standard, so its kinds are listed where those of ontologies are, not in every conversation's tool list
insert into vocabulary (name, iri, about, builtin, taken_at) values
  ('bpmn', 'http://www.omg.org/spec/BPMN/20100524/MODEL', 'a process: its activities, events and gateways, and what flows between them (BPMN 2.0)', true, now())
  on conflict (name) do nothing;
insert into term (name, kind, vocabulary, spread, iri, about)
select t.name, t.kind, 'bpmn', 0.5, 'http://www.omg.org/spec/BPMN/20100524/MODEL#t' || t.local, t.about from (values
  ('Process',                'thing', 'Process',               'activities, events and gateways in the order of their sequence flows'),
  ('Participant',            'thing', 'Participant',           'who takes part in a collaboration; a pool'),
  ('Lane',                   'thing', 'Lane',                  'a part of a process, such as those of one role'),
  ('Activity',               'thing', 'Activity',              'work that is done in a process'),
  ('Task',                   'thing', 'Task',                  'an activity that is not broken down further'),
  ('UserTask',               'thing', 'UserTask',              'a task that a person does with the help of software'),
  ('ServiceTask',            'thing', 'ServiceTask',           'a task that a service does'),
  ('ScriptTask',             'thing', 'ScriptTask',            'a task that the engine does by a script'),
  ('ManualTask',             'thing', 'ManualTask',            'a task that a person does without software'),
  ('SendTask',               'thing', 'SendTask',              'a task that sends a message'),
  ('ReceiveTask',            'thing', 'ReceiveTask',           'a task that waits for a message'),
  ('BusinessRuleTask',       'thing', 'BusinessRuleTask',      'a task that asks business rules'),
  ('SubProcess',             'thing', 'SubProcess',            'an activity with a process inside'),
  ('CallActivity',           'thing', 'CallActivity',          'an activity that calls a process or a task defined elsewhere'),
  ('CatchEvent',             'thing', 'CatchEvent',            'an event that is waited for: it starts something or lets it go on'),
  ('ThrowEvent',             'thing', 'ThrowEvent',            'an event that the process makes happen'),
  ('StartEvent',             'thing', 'StartEvent',            'where a process begins'),
  ('EndEvent',               'thing', 'EndEvent',              'where a process ends'),
  ('IntermediateCatchEvent', 'thing', 'IntermediateCatchEvent', 'where a process waits for something'),
  ('IntermediateThrowEvent', 'thing', 'IntermediateThrowEvent', 'where a process makes something happen'),
  ('BoundaryEvent',          'thing', 'BoundaryEvent',         'what may happen while an activity is done'),
  ('Gateway',                'thing', 'Gateway',               'where ways part or join'),
  ('ExclusiveGateway',       'thing', 'ExclusiveGateway',      'one way of several is taken'),
  ('ParallelGateway',        'thing', 'ParallelGateway',       'all ways are taken'),
  ('InclusiveGateway',       'thing', 'InclusiveGateway',      'each way whose condition holds is taken'),
  ('EventBasedGateway',      'thing', 'EventBasedGateway',     'the way of what happens first is taken'),
  ('ComplexGateway',         'thing', 'ComplexGateway',        'ways are taken by a rule of its own'),
  ('DataObject',             'thing', 'DataObject',            'information that activities read and write'),
  ('DataStore',              'thing', 'DataStore',             'where information is kept beyond the process'),
  ('sequence_flow',           'link', 'SequenceFlow',          'is followed by'),
  ('message_flow',            'link', 'MessageFlow',           'sends a message to'),
  ('data_input_association',  'link', 'DataInputAssociation',  'reads'),
  ('data_output_association', 'link', 'DataOutputAssociation', 'writes'),
  ('attached_to',             'link', 'BoundaryEvent',         'is on the boundary of'),
  ('called_element',          'link', 'CallActivity',          'calls'),
  ('process_ref',             'link', 'Participant',           'carries out')
) as t(name, kind, local, about)
  on conflict (name) do nothing;
update term set parent = w.parent from (values
  ('Task', 'Activity'), ('SubProcess', 'Activity'), ('CallActivity', 'Activity'), ('UserTask', 'Task'), ('ServiceTask', 'Task'),
  ('ScriptTask', 'Task'), ('ManualTask', 'Task'), ('SendTask', 'Task'), ('ReceiveTask', 'Task'), ('BusinessRuleTask', 'Task'),
  ('StartEvent', 'CatchEvent'), ('IntermediateCatchEvent', 'CatchEvent'), ('BoundaryEvent', 'CatchEvent'),
  ('EndEvent', 'ThrowEvent'), ('IntermediateThrowEvent', 'ThrowEvent'), ('ExclusiveGateway', 'Gateway'), ('ParallelGateway', 'Gateway'), ('InclusiveGateway', 'Gateway'),
  ('EventBasedGateway', 'Gateway'), ('ComplexGateway', 'Gateway')
) as w(name, parent)
 where term.name = w.name and term.vocabulary = 'bpmn' and exists (select from term p where p.name = w.parent and p.vocabulary = 'bpmn');

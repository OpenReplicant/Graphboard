-- The first ontology: what the first sources state. `iri` is the published term that is meant.
insert into graphboard.term (name, kind, source, target, spread, iri, about) values
  ('Project',     'thing', null, null, 0.5, 'http://usefulinc.com/ns/doap#Project', 'a piece of work with a repository of its own'),
  ('Decision',    'thing', null, null, 0.5, 'http://www.w3.org/ns/prov#Entity', 'something settled, with its reasons'),
  ('PullRequest', 'thing', null, null, 0.5, 'http://www.w3.org/ns/prov#Activity', 'a change that was proposed and merged'),
  ('File',        'thing', null, null, 0.5, 'https://schema.org/SoftwareSourceCode', 'a file of a project'),
  ('Component',   'thing', null, null, 0.5, 'https://schema.org/SoftwareApplication', 'a part of a running system'),
  ('Turn',        'thing', null, null, 0.5, 'https://schema.org/Message', 'something said to an agent, and its answer'),
  ('Thing',       'thing', null, null, 0.5, 'https://schema.org/Thing', 'named, of no kind yet known');
insert into graphboard.term (name, kind, source, target, spread, iri, about) values
  ('supersedes', 'link', 'Decision', 'Decision', 0.9, 'http://purl.org/dc/terms/replaces', 'takes the place of'),
  ('refers_to',  'link', null, null, 0.5, 'http://purl.org/dc/terms/references', 'names it'),
  ('about',      'link', null, null, 0.4, 'https://schema.org/about', 'is concerned with'),
  ('part_of',    'link', null, null, 0.6, 'http://purl.org/dc/terms/isPartOf', 'belongs to'),
  ('changes',    'link', 'PullRequest', 'File', 0.3, 'http://www.w3.org/ns/prov#wasGeneratedBy', 'altered it'),
  ('depends_on', 'link', null, null, 0.8, 'http://purl.org/dc/terms/requires', 'does not work without it'),
  ('mentions',   'link', null, null, 0.2, 'https://schema.org/mentions', 'the name occurs in it');

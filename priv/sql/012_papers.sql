-- Where in its document a passage stands: "page 3", or the headings above it. For a person who wants to look it up.
alter table graphboard.passage add column place text not null default '';

-- What a folder of papers states.
insert into graphboard.term (name, kind, source, target, spread, iri, about) values
  ('Paper',      'thing', null, null, 0.5, 'https://schema.org/DigitalDocument', 'a file that people read: a contract, a letter, minutes'),
  ('Folder',     'thing', null, null, 0.5, 'https://schema.org/Collection', 'where papers are kept together'),
  ('Author',     'thing', null, null, 0.5, 'http://purl.org/dc/terms/Agent', 'a person or an organisation that papers are from'),
  ('written_by', 'link', 'Paper', 'Author', 0.3, 'http://purl.org/dc/terms/creator', 'who made it');

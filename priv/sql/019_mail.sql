-- What a saved mail in a folder states. Who it is from is written_by, as for any paper; whom it is to had no word.
set search_path = graphboard, public;
insert into term (name, kind, vocabulary, spread, iri, about) values
  ('sent_to', 'link', 'papers', 0.3, 'https://schema.org/recipient', 'whom it was sent to');
insert into term_ends values ('sent_to', 'Paper', 'Author');
update term set about = 'a person or an organisation that papers are from, or are sent to' where name = 'Author';

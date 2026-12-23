-- What a spreadsheet in a folder states. In the same vocabulary as the papers, so that a board that keeps to those takes a folder as it is.
insert into graphboard.term (name, kind, vocabulary, spread, iri, about) values
  ('Table', 'thing', 'papers', 0.5, 'http://www.w3.org/ns/csvw#Table', 'a table of a spreadsheet'),
  ('Row',   'thing', 'papers', 0.5, 'http://www.w3.org/ns/csvw#Row', 'a row of a table, such as an invoice or a customer; its values are in cells');
update graphboard.vocabulary set about = 'files that people read, who wrote them, and what is in their tables' where name = 'papers';

-- What words can mean (`lib/graphboard/source/wordnet.ex`): a kind of concept, as in OntoLex, W3C's vocabulary for words. There are very many, called
-- by the plainest words, so a text does not name them as it names a person or a project: they are looked up only when that kind is asked for.
set search_path = graphboard, public;

alter table term add asked_for boolean not null default false; -- a thing of this kind is named by a text only for who asks for the kind

insert into vocabulary (name, iri, about, builtin) values
  ('words', 'http://www.w3.org/ns/lemon/ontolex#', 'what words can mean, and how the meanings hang together', true)
  on conflict (name) do nothing;
insert into term (name, kind, vocabulary, spread, iri, match, about, asked_for) values
  ('LexicalConcept', 'thing', 'words', 0.3, 'http://www.w3.org/ns/lemon/ontolex#LexicalConcept', null,
   'one meaning, with the words for it; a word that means several things is the word of several of these', true)
  on conflict (name) do nothing;
update term set parent = 'Concept' where name = 'LexicalConcept' and vocabulary = 'words';

create or replace function named_before(ids uuid[]) returns void language sql security definer set search_path = graphboard, public, pg_temp as $$
  insert into mention (passage, node, board)
  select distinct p.id, l.node, p.board from label l join passage p on p.words @@ phraseto_tsquery('english', l.text)
   where l.node = any(ids) and l.kind <> 'key' and l.board in (select may(1)) and p.board in (select may(2))
     and strpos(lower(p.text), l.text) > 0
     and not exists (select from node n join term t on t.name = n.type where n.id = l.node and t.asked_for)
  on conflict do nothing $$;

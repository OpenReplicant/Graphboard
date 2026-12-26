-- What was read, what it claims, what that would be worth and what came of trying it (`lib/graphboard/source/research.ex`). Articles and claims
-- are schema.org's; a question that is looked into is the kind `Question` that is there.
set search_path = graphboard, public;

insert into vocabulary (name, iri, about, builtin) values
  ('research', 'https://schema.org/', 'published work, what it claims, and what came of trying that', true)
  on conflict (name) do nothing;
insert into term (name, kind, vocabulary, spread, iri, match, about) values
  ('Article',   'thing', 'research', 0.5, 'https://schema.org/ScholarlyArticle', null, 'a published paper'),
  ('Claim',     'thing', 'research', 0.6, 'https://schema.org/Claim', null,
   'what a paper says it measured; `State` is what is known of it here, `Chance` that it holds here, `Worth` the share of the goals it would serve if it does'),
  ('Goal',      'thing', 'research', 0.4, null, null, 'what a system is to be better at, with its weight among the others'),
  ('Trial',     'thing', 'research', 0.6, 'http://www.w3.org/ns/prov#Activity', 'broadMatch', 'a change that is tried on a system, or was, with what came of it'),
  ('stated_in', 'link',  'research', 0.6, 'https://schema.org/appearance', null, 'is what this paper says'),
  ('serves',    'link',  'research', 0.4, null, null, 'would bring this goal nearer; `by` is how much'),
  ('tried_by',  'link',  'research', 0.6, null, null, 'was tried here, or is to be, by')
  on conflict (name) do nothing;
insert into term_ends (relation, source, target)
select x.* from (values ('stated_in', 'Claim', 'Article'), ('serves', 'Claim', 'Goal'), ('tried_by', 'Claim', 'Trial')) as x(relation, source, target)
  join term t on t.name = x.relation and t.vocabulary = 'research'
  on conflict do nothing;

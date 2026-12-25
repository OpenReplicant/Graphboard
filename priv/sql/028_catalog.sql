-- A system as Backstage's catalog files describe it (`lib/graphboard/source/catalog.ex`), by Backstage's own names. `Component` is there
-- already. A name that another vocabulary has taken before stays that one's kind.
set search_path = graphboard, public;

-- `taken_at`: from a published standard, so its kinds are listed where those of ontologies are, not in every conversation's tool list
insert into vocabulary (name, iri, about, builtin, taken_at) values
  ('catalog', 'https://backstage.io/docs/features/software-catalog/descriptor-format', 'a system as Backstage''s catalog describes it: what it is made of, who owns it and what it asks', true, now())
  on conflict (name) do nothing;
insert into term (name, kind, vocabulary, spread, iri, about)
select t.name, t.kind, 'catalog', 0.5, 'https://backstage.io/docs/features/software-catalog/' || t.at, t.about from (values
  ('API',          'thing', 'descriptor-format#kind-api',      'what a component offers to others'),
  ('Resource',     'thing', 'descriptor-format#kind-resource', 'what a component needs to run, such as a database'),
  ('System',       'thing', 'descriptor-format#kind-system',   'components and resources that together do one thing'),
  ('Domain',       'thing', 'descriptor-format#kind-domain',   'systems of one area of work'),
  ('Group',        'thing', 'descriptor-format#kind-group',    'a team or another unit of people'),
  ('User',         'thing', 'descriptor-format#kind-user',     'a person as a catalog knows them'),
  ('provides_api', 'link',  'well-known-relations#providesapi-and-apiprovidedby', 'offers'),
  ('consumes_api', 'link',  'well-known-relations#consumesapi-and-apiconsumedby', 'calls'),
  ('owned_by',     'link',  'well-known-relations#ownedby-and-ownerof',           'is answered for by'),
  ('member_of',    'link',  'well-known-relations#memberof-and-hasmember',        'belongs, as a member, to')
) as t(name, kind, at, about)
  on conflict (name) do nothing;
insert into term_ends
select e.relation, e.source, e.target from (values
  ('provides_api', 'Component', 'API'), ('consumes_api', 'Component', 'API'), ('owned_by', null, 'Group'), ('owned_by', null, 'User'),
  ('member_of', 'User', 'Group')
) as e(relation, source, target)
 where exists (select from term t where t.name = e.relation and t.vocabulary = 'catalog')
   and (e.source is null or exists (select from term t where t.name = e.source))
   and exists (select from term t where t.name = e.target)
  on conflict do nothing;

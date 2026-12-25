-- What a service offers, from its OpenAPI 3 description (`lib/graphboard/source/openapi.ex`), by OpenAPI's own names. The API itself is
-- the kind `API` of the vocabulary `catalog` (026). A name that another vocabulary has taken before stays that one's kind.
set search_path = graphboard, public;

-- `taken_at`: from a published standard, so its kinds are listed where those of ontologies are, not in every conversation's tool list
insert into vocabulary (name, iri, about, builtin, taken_at) values
  ('openapi', 'https://spec.openapis.org/oas/v3.1.1.html', 'what a service offers: its operations, and what they take and give (OpenAPI 3)', true, now())
  on conflict (name) do nothing;
insert into term (name, kind, vocabulary, spread, iri, about)
select t.name, t.kind, 'openapi', 0.5, 'https://spec.openapis.org/oas/v3.1.1.html#' || t.at, t.about from (values
  ('Operation',    'thing', 'operation-object',    'one thing that an API can be asked to do'),
  ('Schema',       'thing', 'schema-object',       'the shape of what an operation takes or gives'),
  ('request_body', 'link',  'request-body-object', 'takes, as the body of the request,'),
  ('response',     'link',  'response-object',     'answers with')
) as t(name, kind, at, about)
  on conflict (name) do nothing;

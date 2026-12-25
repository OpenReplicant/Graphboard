-- How a kind that came with Graphboard stands to the published term of its `iri`, by each term's own definition. Null: the kind is that
-- term. Else the term is near, and `match` says how, in SKOS's words: `broadMatch`, it is wider than the kind; `closeMatch`, neither is
-- wholly the other. A kind that an admin has given another `iri` since is left as it is.
set search_path = graphboard, public;

alter table term add match text check (match in ('closeMatch', 'broadMatch', 'narrowMatch'));

-- `changes` goes from the pull request to the file: that is `prov:generated`; `wasGeneratedBy` goes the other way
update term set iri = 'http://www.w3.org/ns/prov#generated', match = 'closeMatch'
 where name = 'changes' and iri = 'http://www.w3.org/ns/prov#wasGeneratedBy';

update term t set match = x.match from (values
  ('Decision',      'broadMatch', 'http://www.w3.org/ns/prov#Entity'),
  ('PullRequest',   'broadMatch', 'http://www.w3.org/ns/prov#Activity'),
  ('Thing',         'broadMatch', 'https://schema.org/Thing'),
  ('Paper',         'broadMatch', 'https://schema.org/DigitalDocument'),
  ('Folder',        'broadMatch', 'https://schema.org/Collection'),
  ('Author',        'broadMatch', 'http://purl.org/dc/terms/Agent'),
  ('supersedes',    'broadMatch', 'http://purl.org/dc/terms/replaces'),
  ('written_by',    'broadMatch', 'http://purl.org/dc/terms/creator'),
  ('Item',          'broadMatch', 'https://www.omg.org/spec/SysML#ItemDefinition'),
  ('Variation',     'broadMatch', 'https://www.omg.org/spec/SysML#Usage'),
  ('Variant',       'broadMatch', 'https://www.omg.org/spec/SysML#Usage'),
  ('Configuration', 'broadMatch', 'https://www.omg.org/spec/SysML#PartUsage'),
  ('File',          'closeMatch', 'https://schema.org/SoftwareSourceCode'),
  ('Component',     'closeMatch', 'https://schema.org/SoftwareApplication'),
  ('Turn',          'closeMatch', 'https://schema.org/Message'),
  ('Table',         'closeMatch', 'http://www.w3.org/ns/csvw#Table'),
  ('Discrepancy',   'closeMatch', 'http://www.w3.org/ns/shacl#ValidationResult'),
  ('Action',        'closeMatch', 'http://www.w3.org/ns/prov#Activity'),
  ('mentions',      'closeMatch', 'https://schema.org/mentions'),
  ('sent_to',       'closeMatch', 'https://schema.org/recipient'),
  ('is_a',          'closeMatch', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'),
  ('satisfies',     'closeMatch', 'https://www.omg.org/spec/SysML#SatisfyRequirementUsage')
) as x (name, match, iri) where t.name = x.name and t.iri = x.iri;

-- Published ontologies taken as vocabularies (`lib/graphboard/ontology.ex`). Of each, what it was taken from is kept: its version,
-- licence and address, a hash of the file and the time. `iri`, the ontology's own, was there already.
set search_path = graphboard, public;

-- `builtin`: it came with this program, whose code names its kinds, so it is not taken out
alter table vocabulary add builtin boolean not null default false,
  add version text, add licence text, add source text, add hash text, add taken_at timestamptz;
update vocabulary set builtin = true where name in ('common', 'concepts', 'work', 'papers', 'systems', 'people');

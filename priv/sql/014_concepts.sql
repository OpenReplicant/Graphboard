-- The ontology in parts. A vocabulary is a set of kinds of things and links that belong together; a board may keep to some of them, and a
-- question may follow the links of one. What a link may join is checked, so that nothing that makes no sense gets in.
set search_path = graphboard, public;

create table vocabulary (
  name text primary key check (name ~ '^[a-z0-9][a-z0-9_.-]{0,59}$'),
  iri text, about text not null default ''
);
insert into vocabulary values
  ('common',   null, 'what any board may need'),
  ('concepts', 'http://www.w3.org/2004/02/skos/core#', 'ideas, the words for them, and how they stand to each other and to published terms (SKOS)'),
  ('work',     'http://usefulinc.com/ns/doap#', 'projects, what was decided and what was changed'),
  ('papers',   'http://purl.org/dc/terms/', 'files that people read, and who wrote them'),
  ('systems',  'https://www.omg.org/spec/SysML#', 'what a system is made of, what may vary, what flows and what must hold (a small part of SysML v2)');

alter table term add vocabulary text references vocabulary, add transitive boolean not null default false; -- a to b to c says a to c
update term set vocabulary = case
  when name in ('Thing', 'refers_to', 'about', 'part_of', 'depends_on', 'mentions') then 'common'
  when name in ('Paper', 'Folder', 'Author', 'written_by') then 'papers'
  when name = 'Component' then 'systems' else 'work' end;
alter table term alter vocabulary set not null;
update term set transitive = true where name in ('part_of', 'depends_on', 'supersedes');

-- what a link may join, each a pair; an empty one is anything, and a link without a pair joins what it likes
create table term_ends (
  relation text not null references term on update cascade on delete cascade,
  source text references term on update cascade, target text references term on update cascade,
  unique nulls not distinct (relation, source, target)
);
insert into term_ends select name, source, target from term where source is not null or target is not null;
alter table term drop column source, drop column target;

insert into term (name, kind, vocabulary, spread, transitive, iri, about) values
  ('Concept',     'thing', 'concepts', 0.5, false, 'http://www.w3.org/2004/02/skos/core#Concept', 'an idea, whatever the words for it'),
  ('broader',     'link', 'concepts', 0.6, true,  'http://www.w3.org/2004/02/skos/core#broaderTransitive', 'is a narrower idea than'),
  ('related',     'link', 'concepts', 0.4, false, 'http://www.w3.org/2004/02/skos/core#related', 'has to do with'),
  ('exact_match', 'link', 'concepts', 0.8, true,  'http://www.w3.org/2004/02/skos/core#exactMatch', 'means the same, in another vocabulary'),
  ('close_match', 'link', 'concepts', 0.5, false, 'http://www.w3.org/2004/02/skos/core#closeMatch', 'means nearly the same, in another vocabulary'),
  ('broad_match', 'link', 'concepts', 0.4, false, 'http://www.w3.org/2004/02/skos/core#broadMatch', 'is a narrower idea than, in another vocabulary'),
  ('is_a',        'link', 'concepts', 0.5, false, 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type', 'is an example of'),
  ('Part',          'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#PartUsage', 'something that a system is made of'),
  ('Port',          'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#PortUsage', 'where something goes into a part or comes out'),
  ('Item',          'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#ItemDefinition', 'what passes between parts'),
  ('Attribute',     'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#AttributeUsage', 'a value that a part has'),
  ('Flow',          'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#FlowUsage', 'something passing from one place to another'),
  ('Variation',     'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#Usage', 'a choice: something that may be one of several'),
  ('Variant',       'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#Usage', 'one of the options of a choice'),
  ('Configuration', 'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#PartUsage', 'a system with its choices made'),
  ('Requirement',   'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#RequirementUsage', 'something that must hold'),
  ('Verification',  'thing', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#VerificationCaseUsage', 'what shows whether it holds, such as a test'),
  ('variant_of', 'link', 'systems', 0.6, false, null, 'is an option of'),
  ('chooses',    'link', 'systems', 0.5, false, null, 'has made the choice for'),
  ('carries',    'link', 'systems', 0.5, false, null, 'is a flow of'),
  ('flows_from', 'link', 'systems', 0.6, false, null, 'begins at'),
  ('flows_to',   'link', 'systems', 0.6, false, null, 'ends at'),
  ('satisfies',  'link', 'systems', 0.5, false, 'https://www.omg.org/spec/SysML#SatisfyRequirementUsage', 'is what has to meet'),
  ('verifies',   'link', 'systems', 0.5, false, null, 'shows whether it holds');
insert into term_ends values
  ('broader', 'Concept', 'Concept'), ('related', 'Concept', 'Concept'), ('exact_match', 'Concept', 'Concept'),
  ('close_match', 'Concept', 'Concept'), ('broad_match', 'Concept', 'Concept'), ('is_a', null, 'Concept'),
  ('variant_of', 'Variant', 'Variation'), ('chooses', 'Configuration', 'Variant'), ('carries', 'Flow', 'Item'),
  ('flows_from', 'Flow', 'Port'), ('flows_from', 'Flow', 'Part'), ('flows_to', 'Flow', 'Port'), ('flows_to', 'Flow', 'Part'),
  ('satisfies', 'Part', 'Requirement'), ('satisfies', 'Variation', 'Requirement'), ('satisfies', 'Component', 'Requirement'),
  ('verifies', 'Verification', 'Requirement');

-- the vocabularies that a board keeps to, beside `common` and `concepts`; a board with none here may use all
create table board_vocabulary (
  board uuid not null references board on delete cascade,
  vocabulary text not null references vocabulary,
  primary key (board, vocabulary)
);

alter table vocabulary enable row level security;
create policy read on vocabulary for select using (true);
create policy manage on vocabulary for all using (is_admin()) with check (is_admin());
alter table term_ends enable row level security;
create policy read on term_ends for select using (true);
create policy manage on term_ends for all using (is_admin()) with check (is_admin());
alter table board_vocabulary enable row level security;
create policy read on board_vocabulary for select using (board in (select may(1)));
create policy manage on board_vocabulary for all using (board in (select may(3))) with check (board in (select may(3)));
grant select, insert, update, delete on vocabulary, term_ends, board_vocabulary to graphboard_app;

-- is `kind` that kind, or a narrower one?
create function is_kind(used text, wanted text) returns boolean language sql stable set search_path = graphboard, public, pg_temp as $$
  with recursive up as (select t.name, t.parent from term t where t.name = used
                        union select t.name, t.parent from term t join up on t.name = up.parent)
  select exists (select from up where name = wanted) $$;

create function kind_fits() returns trigger language plpgsql set search_path = graphboard, public, pg_temp as $$
declare used text; a text; b text; begin
  used := case tg_table_name when 'node' then to_jsonb(new) ->> 'type' else to_jsonb(new) ->> 'relation' end;
  if exists (select from board_vocabulary v where v.board = new.board) and not exists (
      select from term t where t.name = used and (t.vocabulary in ('common', 'concepts')
        or t.vocabulary in (select v.vocabulary from board_vocabulary v where v.board = new.board))) then
    raise exception 'this board does not use %, which is of the vocabulary %', used, (select vocabulary from term where name = used)
      using errcode = '23514';
  end if;
  if tg_table_name = 'edge' and exists (select from term_ends where relation = used) then
    select type into a from node where id = new.source;
    select type into b from node where id = new.target;
    if not exists (select from term_ends e where e.relation = used
        and (e.source is null or is_kind(a, e.source)) and (e.target is null or is_kind(b, e.target))) then
      raise exception '% does not go from % to %, but %', used, a, b,
        (select string_agg(format('from %s to %s', coalesce(source, 'anything'), coalesce(target, 'anything')), ', or ' order by source, target)
           from term_ends where relation = used) using errcode = '23514';
    end if;
  end if;
  return new;
end $$;
-- after `ends_seen`, in the order of their names: of an end that one may not see, nothing is said but that it is not there
create trigger kind_fits before insert or update of type on node for each row execute function kind_fits();
create trigger kind_fits before insert or update of source, target, relation on edge for each row execute function kind_fits();

-- The words for a thing: its name, its key and the others it is called by (`labels` among its properties), as small letters. In a table of
-- their own because of row security: Postgres uses an index then only for a plain comparison, not for one of lower(name).
create table label (
  node uuid not null references node on delete cascade,
  board uuid not null references board on delete cascade,
  text text not null,
  kind text not null check (kind in ('name', 'label', 'key')),
  primary key (node, text)
);
create index on label (text);
create index on label (board);
alter table label enable row level security;
create policy read on label for select using (board in (select may(1)));
grant select on label to graphboard_app;

create function labels_of(n node) returns table (text text, kind text) language sql stable set search_path = graphboard, public, pg_temp as $$
  select distinct on (l) l, k from (
    select lower(n.name) l, 'name' k, 1 o union all
    select lower(x), 'label', 2 from jsonb_array_elements(case jsonb_typeof(n.props -> 'labels') when 'array' then n.props -> 'labels' else '[]' end) j,
      lateral (select j #>> '{}' as x where jsonb_typeof(j) = 'string') s union all
    select lower(n.key), 'key', 3) a
  where length(l) between 3 and 300 order by l, o $$;

create function relabel() returns trigger language plpgsql security definer set search_path = graphboard, public, pg_temp as $$ begin
  delete from label l where l.node = new.id and not exists (select from labels_of(new) x where x.text = l.text and x.kind = l.kind and l.board = new.board);
  insert into label (node, board, text, kind) select new.id, new.board, x.text, x.kind from labels_of(new) x on conflict do nothing;
  return null;
end $$;
revoke execute on function relabel() from public;
create trigger relabel after insert or update of name, key, props, board on node for each row execute function relabel();
insert into label (node, board, text, kind) select n.id, n.board, x.text, x.kind from node n, labels_of(n) x;

-- as in 013, now by every word for them but the key
create or replace function named_before(ids uuid[]) returns void language sql security definer set search_path = graphboard, public, pg_temp as $$
  insert into mention (passage, node, board)
  select distinct p.id, l.node, p.board from label l join passage p on p.words @@ phraseto_tsquery('english', l.text)
   where l.node = any(ids) and l.kind <> 'key' and l.board in (select may(1)) and p.board in (select may(2))
     and strpos(lower(p.text), l.text) > 0
  on conflict do nothing $$;

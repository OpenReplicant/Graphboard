# Ontology catalogs, mapping and learning: what graphboard adds to Cognee (2026-12-12)

Status: decided (Substrate S-255, S-256). Steps 2 and 3 are built; steps 4 and 5 are next.

## The owner's direction

> next i think we should remove any custom vocab and just choose from catalogs of ontologies... a default upper
> ontology and any domain ontologies that make sense

> the vocab mapping matters, and its maybe something graphboard adds on top of cognee as one of the features... plenty
> of vocab mapping options, and the concept of ontology catalogs will help that selection, they are essentially a typed
> search space. the skill of learning through graph mapping is really where we started this project and where it can
> go now... there's a generic learner and domain-specific modelers

> yes, go ahead with gist over BFO as default

## The split

Cognee stores the graph, extracts from text, and grounds what it extracts in the ontologies a cognify names: it
uploads OWL files (`/api/v1/ontologies`), a cognify names several (`ontology_key`), names are matched to classes at write
and query time, and `owl:equivalentClass` and `owl:sameAs` are followed when `ONTOLOGY_REASONING=owl_rl`. Graphboard
adds three things Cognee does not have:

1. **Catalogs of ontologies as a typed search space.** Every class and property of the ontologies `ontologies.yaml` pins,
   with its label, definition, parents and (for a property) its domain and range, in one Cognee dataset
   (`gb_ontologies`), found by meaning. "What class is this?" and "what relation joins these?" are answered with
   published terms.
2. **Vocabulary mapping.** "This term matches that one", kept as an SSSOM mapping with its confidence and
   justification (the business pack's SSSOM file is the first set). Exact matches go to Cognee as equivalences, so its grounding follows
   them; close and related matches stay mappings only. The file format (OWL, SSSOM) is a detail.
3. **Learning through graph mapping.** A generic learner (the librarian, `docs/librarian-proposal-2026-12-10.md`) makes
   four routine decisions: same as an item on the map or new; which catalog class; which catalog relation; does one term
   match another. Each starts as System 2 following a skill and compiles to System 1 through Cascode's ledger as cases
   accumulate; Morphogen measures whether it improves. Domain modelers are what the packs become: a choice of
   ontologies, the mappings between them, and the encoders and guidance for a domain, with no words of their own.

## The default: gist over BFO

- **gist** 14.1.0 (Semantic Arts, CC BY 4.0; 92 classes and 115 properties as catalogued): business-shaped names
  (Organization, Agreement, Task, Project), no inverse properties, domains and ranges used sparingly. Its one condition:
  nothing of ours goes in its namespace.
- **BFO 2020** (ISO/IEC 21838-2:2021; the OWL files CC BY 4.0): the formal upper ontology, too abstract to label items
  with ("generically dependent continuant"), so it sits under gist.
- **gistBFO** 0.4.0 (CC BY 4.0) places gist's classes under BFO's (gist:Organization under BFO's object aggregate). It
  was written against gist 14.0.0; 14.1.0 is a compatible minor release.

Domain ontologies loaded with them: W3C ORG, FOAF, PROV-O, SKOS and schema.org 30.1. The business pack's other picks
(BPMN, DMN, OCEL, Valueflows, BMM) come next: BPMN, DMN and OCEL publish no OWL file, so each needs an OWL form found in
a catalog (BBO for BPMN, for one) or stays a mapping target only.

## What is built (step 2)

- `ontologies.yaml`: each ontology and bridge pinned (a release or commit URL and its file's sha256), with its title,
  version, namespace and licence; `default: [gist, bfo]`.
- `ontologies.py` and `graphboard.py ontologies load|search|list`: fetch what is not cached, check each digest, send it.
- `graphboard_cognee/ontologies.py`, routes `POST /graphboard/v1/ontologies`, `POST .../ontologies/search`,
  `GET .../ontologies`: each term a `CatalogClass` or `CatalogProperty` node whose `ontology_uri` is its IRI, its label
  and definition embedded, its parents also edges (a bridge adds parents across ontologies). A reload puts again only
  what changed.

Checked live (scratch Cognee with access control on, the stack's Qwen3 embedder): 2,890 terms from 7 ontologies and the
bridge in 2½ minutes; a reload with nothing changed in about a second; Cognee's own SPARQL on the dataset gives
`gist:Organization rdfs:subClassOf BFO_0000027` under the real IRIs.

**Search quality.** Ten descriptions, each with the terms that would be right (hit in the top 5, and mean reciprocal
rank):

| scope | hit@5 | MRR |
|---|---|---|
| all seven ontologies | 7/10 | 0.53 |
| gist, BFO, ORG, FOAF, PROV-O, SKOS (no schema.org) | 9/10 | 0.61 |

schema.org's 922 classes crowd the rest out ("a company that supplies parts to us" finds `AutoPartsStore`), so a search
is scoped to the ontologies a board uses. Qwen3's query instruction was tried and set aside: 6/10 and 10/10, MRR 0.38
and 0.60, no better on ten cases. Ten cases measure little; the learner's own check (step 5) is the real measure.

## What is built (step 3): mappings

Owner (2026-12-12): "go on with step 3, mappings"; and, of a word of mine, "'claim nodes'? is this more residue?" It
was: SSSOM already names the thing. A mapping (`sssom:Mapping`) is one row of a mapping set: subject, predicate,
object, justification, confidence, comment.

- `ontologies.yaml` lists mapping sets under `mappings:` (a file in this repository, or a pinned URL). The first is the
  business pack's `mappings.sssom.tsv` (35 rows).
- Each mapping is a node in `gb_ontologies` (type `sssom:Mapping`, stored as `CatalogMapping`), joined to the
  catalogued terms it names by `sssom:subject_id` and `sssom:object_id`; two catalogued terms also get a direct edge
  under the mapping's predicate (`skos:exactMatch`, ...). Terms outside the catalog (Valueflows, BPMN) keep their
  IRIs from the set's `curie_map`.
- `graphboard.py ontologies mappings org:Organization` lists the mappings naming a term, most confident first.
- A load also puts each ontology, each bridge and one file of axioms (`gb-mappings`) in Cognee's ontology store, under
  keys a cognify names (`ontology_key`). The axioms: an exact match at 0.9 confidence or more becomes
  `owl:equivalentClass` or `owl:equivalentProperty`, a broad or narrow match `rdfs:subClassOf` or
  `rdfs:subPropertyOf`; close and related matches stay mappings only. Each file is replaced only when its text changes.
- Substrate's Cognee gets `owlrl` 7.1.4 (its `ontology` extra, the version its lock holds) and
  `ONTOLOGY_REASONING=owl_rl`.

Checked live (scratch Cognee, then Cognee's own `RDFLibOntologyResolver` on the files as Cognee stored them):

| ontologies named | reasoning | triples | time | what "person" grounds to, and its parents |
|---|---|---|---|---|
| FOAF, schema.org, mappings | none | 18,149 | 0.7 s | foaf:Person; agent, spatialthing |
| FOAF, schema.org, mappings | owl_rl | 33,578 | 14 s | foaf:Person; also person, thing (schema.org's, through the exact match) |
| gist, BFO, gistBFO, ORG, mappings | none | 4,176 | 0.2 s | gist:Person; a restriction only |
| gist, BFO, gistBFO, ORG, mappings | owl_rl | 8,949 | 4.9 s | gist:Person; also BFO's entity, continuant, independent continuant (through the bridge) |

So equivalences and the bridge are followed. Two limits of Cognee's grounding showed:

- **It matches by local name only.** Classes are looked up by the last part of their IRI, so `org:Organization`,
  `foaf:Organization`, `gist:Organization` and `schema:Organization` are one key and the last one loaded wins
  ("organization" grounded to ORG's, not gist's). Naming many ontologies in one cognify loses the default's terms.
  Graphboard's catalog search (by meaning, scoped, by IRI) is what picks the term; step 4 has to hand Cognee the
  chosen IRI, or name few ontologies in the order that should win.
- **owl_rl leaves blank nodes in the walk** (the restrictions gist uses), which show up as `is_a` targets with
  generated names, and it costs seconds on each cognify.

Both are candidates for an issue or pull request to Cognee (the owner decides).

## Next

4. **Modelers.** Each pack names its ontologies (the default plus its domains) and uses only their terms: its types
   and relations become catalog terms, and the board's schema (S-254) lists the classes it adopted. Pack concepts with
   no term found in a search (design's slot, option, port, connection; agent's goal and rule; experience's fact and
   rule) are searched for in the wider catalogs (LOV, OBO Foundry, BioPortal) and mapped, or dropped. A relation's
   `affects:` (which way impact runs) becomes a setting on the term, not a term. `define_type` adopts a catalog class.
   The pack's ontologies go to Cognee's ontology store, and a cognify into the board names them.
5. **The learner's four decisions,** as a skill first, then measured: extraction and mapping on held-back maps.

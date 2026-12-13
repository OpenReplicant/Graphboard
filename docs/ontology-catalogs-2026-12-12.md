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
2. **Vocabulary mapping.** "This term matches that one", written in the Turtle Cognee reads: an OWL axiom where the
   match is sure (Cognee's reasoning follows it), a SKOS mapping property where it is not.
3. **Learning through graph mapping.** A generic learner (the librarian; its proposal is in git history) makes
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
and 0.60, no better on ten cases. Ten cases measure little; on step 5's 73 words it helps (below).

## What is built (step 3): mappings

Owner (2026-12-12): "go on with step 3, mappings". It was first built on SSSOM; then, asked whether SSSOM was the
simplest way or Cognee's own: "we can drop SSSOM in favor of what cognee reads directly ... any interchange can be added
later, but keep it simple". Cognee has no mapping feature: it reads OWL files and, under `owl_rl`, follows their axioms.
So a mapping is a statement in a Turtle file Cognee reads as it is, and `ontologies.yaml` lists such files as
**bridges**, beside gistBFO:

- Where a match is sure, an OWL axiom: `owl:equivalentClass` / `owl:equivalentProperty`, or `rdfs:subClassOf` /
  `rdfs:subPropertyOf` (the catalog takes these as parents).
- Where it is not, a SKOS mapping property: `skos:exactMatch`, `closeMatch`, `broadMatch`, `narrowMatch`,
  `relatedMatch`. Cognee's reasoning passes these by; they are for the learner and for people.
- The first is the business pack's `ontology/mappings.ttl`: its terms matched to the business models searched for
  them (Valueflows, BPMN, DMN, OCEL, BMM, schema.org).
- A load gives each catalogued term its `matches` (read from both sides; broad and narrow turn round when read from
  the object), and joins two catalogued terms by an edge named for the predicate. `graphboard.py ontologies mappings
  org:Organization` lists them.
- A load also puts each ontology and each bridge in Cognee's ontology store, under keys a cognify names
  (`ontology_key`, `gb-<prefix>`); each is replaced only when its text changes.
- Substrate's Cognee gets `owlrl` 7.1.4 (its `ontology` extra, the version its lock holds) and
  `ONTOLOGY_REASONING=owl_rl`.

Checked live (scratch Cognee, then Cognee's own `RDFLibOntologyResolver` on the files as Cognee stored them):

| ontologies named | reasoning | triples | time | what "person" grounds to, and its parents |
|---|---|---|---|---|
| FOAF, schema.org, a bridge | none | 18,149 | 0.7 s | foaf:Person; agent, spatialthing |
| FOAF, schema.org, a bridge | owl_rl | 33,578 | 14 s | foaf:Person; also person, thing (schema.org's, through the exact match) |
| gist, BFO, gistBFO, ORG, a bridge | none | 4,176 | 0.2 s | gist:Person; a restriction only |
| gist, BFO, gistBFO, ORG, a bridge | owl_rl | 8,949 | 4.9 s | gist:Person; also BFO's entity, continuant, independent continuant (through the bridge) |

So equivalences and the bridge are followed. Two limits of Cognee's grounding showed:

- **It matches by local name only.** Classes are looked up by the last part of their IRI, so `org:Organization`,
  `foaf:Organization`, `gist:Organization` and `schema:Organization` are one key and the last one loaded wins
  ("organization" grounded to ORG's, not gist's). Naming many ontologies in one cognify loses the default's terms.
  Graphboard's catalog search (by meaning, scoped, by IRI) is what picks the term; step 4 has to hand Cognee the
  chosen IRI, or name few ontologies in the order that should win.
- **owl_rl leaves blank nodes in the walk** (the restrictions gist uses), which show up as `is_a` targets with
  generated names, and it costs seconds on each cognify.

Both are candidates for an issue or pull request to Cognee (the owner decides).

## What is built (step 4): packs as modelers

Owner (2026-12-12), asked whether an item's type is the term itself or a word bound to one: "this is where mapping
comes in, any should do". So a pack keeps its words as labels, and each names a catalog term:

    resource: {term: "prov:Entity", match: broad, color: ...}
    ownedBy:  {term: "^gist:owns", labels: [Owned by, Owns]}

- `term` is a class (a type) or a property (a relation) of an ontology in the catalog; `^` reads a property from the
  target to the source (gist has no inverses). `match` says how near the word is: exact (the default), close, broad,
  narrow or related, as SKOS's mapping properties, from the word to the term. Nothing is minted: `mk:` terms are gone.
- Each pack names its `ontologies:` beyond the default (gist, BFO): business ORG, FOAF, PROV-O; software schema.org,
  PROV-O, FOAF; memory FOAF, SKOS, PROV-O; agent, design and experience SOSA (added to the catalog for this: the W3C/OGC
  Sensor, Observation, Sample and Actuator ontology, for observations, procedures and the properties they act on). A
  board's `ontologies` are in its checked data, for a cognify's `ontology_key`.
- The business pack's own `vocabulary.yaml` and `extensions.yaml` are gone: its words are catalog terms, its four extra
  fields are fields.
- A board's own type or relation (`define_type`, `define_relation`) takes a catalog term, or none yet: what the
  conversation adds has no term until the learner adopts one (step 5). A term that is not the catalog's is a problem.
- The RDF export writes `rdf:type` with the term and each link under its term (turned round for `^`); the board's own
  words stay as `mk:type` and `mk:<relation>`. Prefixes come from the catalog.
- `affects:` stays a setting on the relation.

Left for step 4: the wider catalogs (LOV, OBO Foundry) were not needed; a term chosen with `match: close` or `broad` is
where a better one may be found later.

## What is built (step 5): the learner

Owner (2026-12-12): "go on with step 5, the learner". The learner asks; Cascode decides; the board's approval setting
says what saves, and a person's verdict is what it learns from. `learner.py`:

| decision | where |
|---|---|
| same item or new | `same.py`, as it was (the decider before `remember` makes an item, calibrated on the person's answers) |
| which catalog class, which catalog property | the Cascode skill `skills/learner/adopt-term` |
| does one term match another | the Cascode skill `skills/learner/match-terms` |

- **adopt-term**: for a board's own word with no term, the learner searches the catalog (the board's ontologies, the
  15 nearest) and sends the word, its note, its labels, examples from the board and those terms to `cascode serve
  --skill skills/learner/adopt-term` (`POST /v1/s1/decide`). Actions: `adopt` {term from the found terms, match},
  `adopt_reversed` (a relation read from the other end, written `^term`), `none_fits`. A pick becomes a
  `define_type` or `define_relation` with the term and match, through `approval.submit` as any agent's edit (an
  ontology change waits for the person unless the setting is auto); one Cascode held waits as "the learner is unsure".
- **match-terms**: two catalog terms in, a SKOS mapping property (`exact_match` ... `related_match`) or `no_match`
  out; `graphboard.py learn match A B` prints the Turtle line a bridge file takes.
- **The outcome**: when a person approves or rejects a learner's proposal in Review (the `who` that already marks a
  person's decision for `same.py`), the decision's outcome goes back, `POST /v1/s1/outcome` {feedback accept|reject,
  label optimal|wrong, label_source human}. An agent's approval is not an outcome. Nothing else is learned from.
- Configured beside the boards, local addresses only: `learner: {adopt-term: http://127.0.0.1:8098, match-terms: ...}`
  in `graphboard.yaml`. Off when absent. `graphboard.py learn FOLDER [--dry-run]`; MCP tools `learn` and `terms` (the
  catalog search for an agent picking a term itself).
- The skills were written with Cascode's `write_skill` (system1-skills v0) and pinned with `cascode pin`.

**Measured on held-back maps** (`bench/terms.py`): every word of the core and the packs with its hand-chosen term (73:
38 types, 35 relations) is put to the learner as though it had none, and the choice compared. Scratch Cognee with the
catalog (2,926 terms), the stack's Qwen3-Embedding-0.6B, and System 1 alone (`--arm s1_only`) on the local decider
(pplx-decider-flash v1.3, untrained on this skill, no calibration yet):

| | share of the 73 |
|---|---|
| chosen term first in the search, bare query (word: note) | 0.11 |
| among the first 8, bare query | 0.32 |
| first, with Qwen3's query instruction and the labels | 0.30 |
| among the first 8 / 15 / 30, with them | 0.58 / 0.67 / 0.70 |
| System 1's pick is the chosen term | 0.30 (0.45 where the search found it) |
| of those, the match agrees too | 0.64 |
| said none fits | 0.34 |

- The query form was chosen on these same 73 words (four wordings, within 0.03 of one another), so 0.58 is a little
  flattering; the instruction itself (0.32 to 0.56) is the finding.
- The search, not the pick, is most of the loss: 22 of the 73 chosen terms are not in the first 30. 14 of the 22 are
  relations, and 19 were chosen by hand as close or broad, far in meaning by nature (`tests` for gist:isAbout,
  `makes` for prov:generated). schema.org crowds the software pack as it did in step 2 (`calls` finds
  schema:callSign, `library` schema:Library). Some found terms are fair rivals to the hand choice (`produces` finds
  gist:isProducedBy, which read reversed is right).
- Some misses are fair: `person` picked gist:Person, not foaf:Person; `project` gist:Project, not foaf:Project. No
  bridge says they are equivalent, so they count wrong (the bench counts a bridged equivalent as right).
- System 1's confidence does not yet tell right from wrong (mean 0.49 on right picks, 0.48 on wrong), so there is
  nothing to calibrate: every pick should wait for a person, which it does. It compiles as outcomes accumulate.
- I first wrote here that System 2 was not run because NIM answered 429 through Substrate's gateway and the gateway
  had no route to the local decider. Both were wrong: the 429 was the model I chose (GLM-5.3 Flash, which NIM's free
  tier was refusing, S-244), and the gateway does route System 1 to the decider (checked 2026-12-12).

System 2 on the skill (`cascode serve --arm pair_step`, System 2 Nemotron 3.5 Super VL on NIM; 2026-12-12), the
same 73 words, beside System 1 alone:

| | System 1 alone | System 1, then System 2 when unsure |
|---|---|---|
| pick is the chosen term | 0.30 | 0.44 |
| where the search found it (49) | 0.45 | 0.65 |
| decided by System 2 | | 53 of 73, of which right 0.51 (System 1 alone 0.32 on the same words) |
| kept by System 1 (confident) | | 20, of which right 0.25 |
| said none fits | 0.34 | 0.26 (19; for 8 of them the term was found) |
| time per word | about 1 s | median 39 s when System 2 answers |

- System 2 is worth its time on this skill: of the words found, two in three are now right.
- System 1's confidence is still no signal: the 20 it kept were right less often than those it handed over, and its
  confidence on right and wrong picks is 0.46 and 0.44. Its first answer agreed with System 2's on 28 of 53.
- Each decision System 2 makes is sent back as System 1's outcome, labelled `s2_audit` (`learner.audited`); a
  person's verdict stays `human`, fitted apart. The 56 labels of this run went through `cascode calibrate
  --source s2_audit`: curves fitted (ECE 0.15), no threshold, since Cascode sets one only from 200 labels per risk
  level. These labels come only from what System 1 handed over, so its confident picks are labelled only by people.
- Through Substrate's gateway the same run works as served by Substrate's `scripts/memory.sh` (6 of 6 on a trial,
  4 by System 2). (`--out` keeps the rows; `bench/results/` is not committed.)

## Next

- Labels enough to calibrate System 1 (200 per risk level), from people and System 2; and a sample of System 1's
  confident picks put to System 2, since those are never handed over.
- The bench as a Morphogen cell. Built: 66 held-out words (36 types, 30 relations, 2026-12-12), written by Claude,
  their answers kept by the owner outside the repository; `bench/terms.py --words` prints the picks with no answers,
  `bench/terms_score.py` scores them from `MORPHOGEN_PRIVATE`, and `--export-packs` makes the 73 pack words the search
  set. Left: the owner marks the cell, and the run reaches Cognee and the learner from Morphogen's sandbox.
- The search: relations most; a bridge between same-meaning terms (gist:Person, foaf:Person) helps both search and
  scoring.

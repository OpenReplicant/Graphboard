# Handoff (current state, for a fresh session)

Read this, then `README.md`. What Cognee replaced and what graphboard keeps: `docs/distro-check-2026-12-12.md`. Lasting ideas and measured results: `docs/principles.md`.
The ontology direction and its steps: `docs/ontology-catalogs-2026-12-12.md`. How we got here is in git history,
Substrate's `DECISIONS.md` (history only; the old plans, proposals and diary are in git); none of it is a reason to keep an old part.

## What this is
**graphboard** (formerly mapkit) is Substrate's map and memory. A **board** is a typed graph of anything, every item
citing the lines it came from, kept in its own Cognee dataset (Cognee is the memory engine, Substrate S-246; no
Postgres, S-247). graphboard adds what Cognee lacks, as plugins in `graphboard_cognee/` (the quote-keeping NuExtract
extractor, Cascode's fact check, the board routes) and as tools: checks, approval and undo, recall, export, SPARQL,
answers to the harness (`answers.py`). In Substrate a manager agent is to load graphboard's skills and tools (S-239;
not built, so Substrate still starts `graphboard.py agent`). Apache-2.0 (LICENSE still has the owner-name placeholder).

*Current direction, 2026-12-17 (Substrate S-308):* graphboard becomes a pack on Cognee plus **three agents** that write
Morphogen's files: the **system mapper**, the **blueprint designer** and the **catalog researcher**. They work in Cognee
and export the map, blueprints and catalogs into git in Morphogen's `morphogen-spec`, with Backstage as a second export.
**Cognee is graphboard's** in Substrate's stack: its datasets, users (the agent's and the learners' included) and the
provenance setting; Morphogen neither reads nor administers it. Moving out: the window, `boardenv.py`, `cascode_board.py`
and `packs/agent` to Cascode (its Cognee observer and environment); the per-turn "what each agent saw" record to
Morphogen. Whether to keep `ledger.py` (who changed which field, which Cognee's provenance does not record) is the
owner's open question. The old UIs below retire once Cognee's UI, Viewspace and Substrate's agent replace them.
*Built, 2026-12-17:* the three agents are skills (`skills/system-mapper`, `skills/blueprint-designer`,
`skills/catalog-researcher`) around one decoder in the software pack, `morphogen` (`packs/software/scripts/morphogen.py`):
`graphboard.py run FOLDER morphogen` writes a Map and a Catalog, or a Blueprint on a board whose `client.yaml` says
`morphogen_kind: blueprint`, to `morphogen_out` (else `graph/morphogen/`). By default the files live beside the code
they describe, and a system of several repositories keeps them in the one that pins the others (Substrate): the
owner's open question 6, answered "whatever you think is best", so it can be revisited. The `remove` mark, the
Backstage export and per-catalog boards are not written yet.

## Where things are
- **A board** is its Cognee dataset (S-253; `storage.py`, `graphboard_cognee/board.py`). Its folder keeps sources and
  exports: files come in by `ingest`, go out by `export` (`graph/`). Each save sends the board's words to the dataset
  as Cognee's graph schema (S-254). Still files: `same.jsonl`, `client.yaml`, `material/`, `notes/`.
- **Words are catalog terms** (S-255, S-257): `ontologies.yaml` pins gist over BFO 2020 (through gistBFO) by default,
  with ORG, FOAF, PROV-O, SKOS, SOSA and schema.org; `graphboard.py ontologies load|search|list|mappings` and the
  `gb_ontologies` dataset. Every pack word names a `term` and its `match`; bridges are Turtle Cognee reads (OWL where
  sure, SKOS mapping properties where not). Nothing is minted. Cognee grounds by local name only, so same-named
  classes collide.
- **The learner** (S-258): `learner.py` asks the Cascode skills `skills/learner/adopt-term` and `match-terms`
  (`cascode serve`, `learner:` in graphboard.yaml) which term a board's own word means; the pick waits in Review and a
  person's verdict goes back to Cascode as the outcome. Same-or-new stays `same.py`. Measured by `bench/terms.py`.
- **Kept until their replacement exists:** `dashboard.py`, `chat.py`, `cms.py` (until the desktop shows boards and
  Review); `agent.py`, `local.py`, `bench/run.py`, `neutral.py` (until the manager); the word scorer in `recall.py`.
- Old names still in code (`map`, `client.yaml`, `~/Clients`) wait for the owner's names or the UI's next rework.

## Open
- The learner's calibration: 200 labels per risk level (people's verdicts; System 2's as `s2_audit`), and a sample of
  System 1's confident picks put to System 2. Morphogen judging the learner: the held-out words and scorer are built (`bench/terms_score.py`); the cell is the owner's to mark, and its run needs Cognee and the learner reachable from the sandbox.
- Search for relations (most of the learner's misses); bridges such as gist:Person to foaf:Person.
- A cognify into a board dataset with NuExtract running; a run of the fact check against a live decider.
- Recall's word and link walk measured against search over the nodes; no recall benchmark run.
- Same-or-new for extracted entities through Cascode (Cognee merges by name); board sync by item; graphboard's undo
  or Cognee's own versioning; nothing starts `watch` for outside sources.

## Measured
- Term search on the packs' 73 words: the chosen term among the first 15 found for 67%, with Qwen3's query
  instruction. The learner picks the chosen term for 30% alone, 44% with System 2 when unsure (65% where found);
  System 1's confidence does not yet tell right from wrong. Details in the ontology doc.
- PET and Re-DocRED results (`docs/principles.md`) came from benches since removed; their data under `bench/data/`
  (`pet`, `pet-spacy`, `redocred/`) can be deleted.

## Not proven
The agent has never run end to end with a model, nor with Cascode and Morphogen. No Morphogen verdict on graphboard
yet. The Tolman-Eichenbaum idea is recalled, not read.

## The other parts
- **Cascode** (`../Dual-Process Harness`): decisions and calibration; `cascode serve` for a skill.
- **Morphogen** (`../Morphogen`): the judge. A person marks cells. *Current direction, 2026-12-17 (S-308):* also the
  keeper, which deploys what its CI judge passed; it reads the files graphboard's agents export, never Cognee.
- **Substrate** (`../Substrate`): composes them, pins versions in `repos.yaml`, runs the gateway and the stack; home
  of the manager (S-239).

## How to work with the owner
Ask before downloading. Commit only when asked. Published benchmarks, not our own tests. Small core, modular. Backends
only for an advantage. Only the Decider Flash v1.3 v4-noncausal decision model. No coined words: the standard's own
term. Say plainly what is unverified or was wrong.

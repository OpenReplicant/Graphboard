# Handoff (current state, for a fresh session)

Read this, then `README.md`. What Cognee replaced and what graphboard keeps: `docs/distro-check-2026-12-12.md`. Lasting ideas and measured results: `docs/principles.md`.
The ontology direction and its steps: `docs/ontology-catalogs-2026-12-12.md`. How we got here is in git history,
Substrate's `DECISIONS.md` (history only; the old plans, proposals and diary are in git); none of it is a reason to keep an old part.

## What this is
**graphboard** (formerly mapkit) is what plugs into Cognee for Substrate: plugins, pipelines and packs, with Cognee's page
as the view (S-312). The mapping skills are to move to Morphogen. A **board** is a typed graph of anything, every item
citing the lines it came from, kept in its own Cognee dataset (Cognee is the memory engine, Substrate S-246; no
Postgres, S-247). graphboard adds what Cognee lacks, as plugins in `graphboard_cognee/` (the quote-keeping NuExtract
extractor, Cascode's fact check, the board routes) and as tools: checks, approval and undo, recall, export, SPARQL,
answers to the harness (`answers.py`). Substrate (S-322) builds Cognee with the plugins at the commit its `repos.yaml`
pins and uses nothing else of graphboard. The full app is at the tag `archive/app-1`. Removed 2026-12-19, kept at the tag
`archive/app-2`: `agent.py` and the Claude Code plugin (`hooks/`, `.claude-plugin/`, `scripts/plugin.sh`), `bench/run.py`
and `neutral.py`, `scripts/serve-inkling.sh`, `cascode_board.py`. Apache-2.0 (LICENSE still has the owner-name placeholder).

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
- Graphboard no longer imports Cascode; the fit in `calibrate.py` is its own. Removed on 2026-12-21
  (S-312 retires them; in git before that): the views (`page.html`, `views/`, `vendor/`, `render`), `window.py` and `boardenv.py`
  with the agent pack's scripts. `mcp_server.py` stays: Cognee's has no checked edits. Still to judge against Cognee's own: the word scorer in `recall.py`.
- Still to move to Morphogen: the mapping skills (`skills/map`, `skills/graph`, `skills/concepts`).
- Old names still in code (`map`, `client.yaml`, `~/Clients`) wait for the owner's names.

## Open
- The learner and the fact check ask `cascode serve`, which went with Cascode's Python (its tag `archive/python-2`).
  Nothing answers that contract now; a decision tier in Cascode's Elixir loop is the likely replacement.
- The learner's calibration: 200 labels per risk level (people's verdicts; System 2's as `s2_audit`), and a sample of
  System 1's confident picks put to System 2. Morphogen judging the learner: the held-out words and scorer are built (`bench/terms_score.py`); the
  cell is the owner's to mark, and is commented out in `catalog-info.yaml`: its run used Substrate's
  `scripts/kaggle/learner.py` (Substrate's tag `archive/scripts-1`) and `cascode serve`, both gone.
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
No Morphogen verdict on graphboard yet. The Tolman-Eichenbaum idea is recalled, not read.

## The other parts
- **Cascode**: the agent loop, in Elixir.
- **Morphogen**: supervises and watches the loops, and judges changes (a person marks cells); takes the mapping skills.
- **Substrate**: a compose file and configuration; pins versions in `repos.yaml` and builds Cognee with these plugins.

## How to work with the owner
Ask before downloading. Commit only when asked. Published benchmarks, not our own tests. Small core, modular. Backends
only for an advantage. Only the Decider Flash v1.3 v4-noncausal decision model. No coined words: the standard's own
term. Say plainly what is unverified or was wrong.

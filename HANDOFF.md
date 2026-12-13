# Handoff, 2026-12-07 (written for a fresh session)

> Dated; parts are out of date (the branch, test counts, the rename steps). Current: `README.md`, the boards design and
> its build plan (`docs/boards-design-2026-12-11.md`, `docs/boards-build-plan-2026-12-12.md`). In Substrate, graphboard
> is the map and memory: a manager there is the agent the person talks to and loads graphboard's skills and tools
> (Substrate S-239, 2026-12-12; not built, so Substrate still starts `graphboard.py agent`).

Short current state. Design: `docs/architecture.md` (read it). Measured results and lasting ideas: `docs/principles.md`.
Interfaces with the other parts: `docs/interface.md` (its owner-decision list is stale). `docs/diary-2026-12.md` is history only.

## What this is
**graphboard** (was mapkit): a blackboard graph. A shared, typed index over sources that stay where they live; observers,
encoders, processors and decoders work from it; agents come in over MCP and hooks, people through a UI. Today it is still
mostly the board tool it grew from: one folder per board, cited items, checks, approval, dashboard, agent mode.
`board.py` is the interface to the shared space. "Nexus" names nothing; it describes sources converging.
It is Substrate's map and memory. Apache-2.0 (LICENSE still has the owner-name placeholder).

## State
- Branch `general-graph-map`, pushed to `github.com/OpenReplicant/Graphboard` (public). `./test.sh`: 109 tests pass, 1 skipped
  without a database.
- The owner is renaming the folder (it was `~/Projects/mapkit`) and will set up the GitHub repo when it is time, keeping
  history; `OpenReplicant/kernel` is to be archived, not overwritten.
- `board.py` covers the MCP server, interfaces and command line. `approval`, `recall`, `graph`, `reshape`, `selfmap`, pack
  scripts, notes, fetch and file reads still use the board folder directly.

## Built 2026-12-07 (the owner asked for "all of it")
- Harness requests: `link_fields` on links (exported as edge `fields`; reified in Turtle); the experience pack writes
  `transition` links with counts; `engine.py` (removed 2026-12-12: Cognee is the memory engine); `answers.py` (`queries.yaml`,
  MCP `answer`, `graphboard.py answer`, `POST /c/<board>/v1/systemone`; a request's `state.facts` joins the board for that
  call; a query's `known:` says what must be there before it answers).
- `sealed: true` in `client.yaml` (`sealing.py`): no evaluation names in the graph or a request; check, export, query
  and answers only. A graph instance is called a **board**, not a map (owner, 2026-12-08);
  "Map" stays as the verb; code names, URLs and `skills/map` are unchanged.
- Outside sources: `sources:` in `client.yaml`, `sources.py` (locator with fingerprint, stale, `graphboard.py watch`).
- Postgres was the engine of choice (owner, 2026-12-07) until Cognee (Substrate S-246, S-247); see "Cognee overhaul" below.

Gaps: the first answer after a change rebuilds the graph (445 ms on 91 items, then 5 ms); nothing
starts `watch`; in `approve: add` mode a changed file's update waits for the user; the content screen cannot open an
outside source's file; the stale display was not looked at in a browser.

Old names still around, and when each goes: `docs/deprecations.md`.

Demo run, 2026-12-08 (throwaway folder): Sonnet and Haiku both remembered, recalled, made a skill and decided; neither
recorded an outcome in a later session or got a verdict. The harness has since added `recent_decisions`; not rerun.
The draft PET cell (`policy/`) went with the GLiNER extraction stack on 2026-12-12; no Morphogen cell is marked here.

## Next
The observation record (`docs/architecture.md`), one set of module kinds, `allowed`, actions.

## Cognee overhaul (2026-12-12, one PR; supersedes the order in docs/plan-cognee-2026-12-12.md)
Cognee is the memory engine (Substrate S-246) and Postgres is not required (S-247). Added: `graphboard_cognee/` (plugins
run inside Cognee's process: the NuExtract extractor under the quote rule, Cascode's fact check on each extracted edge
(`factcheck.py`, `--cascode URL`, off by default; Cascode's `skills/factcheck`), the server with graphboard's `/graphboard/v1/boards/...` routes);
`recall.py` takes "near in meaning" from the board's own dataset in place of a local embeddings server. Removed:
`engine.py`, `enginewire.py` and the dashboard's `/engine/` route; `providers.py`; the `instance` and `gateway` commands
(Substrate writes the instance and runs the gateway); `extract.py` (GLiNER and the decision model; Cognee extracts now),
`policy/` and the extraction benches (`bench/pet_*`, `bench/redocred*`, `bench/against.py`), `mockups/`. Still here and why:
`dashboard.py`, `chat.py`, `cms.py` until the desktop shows boards and the Review page; `agent.py` and `local.py` until the
manager (S-239) replaces `graphboard.py agent`; `bench/run.py` and `neutral.py` with them; the word scorer in `recall.py`
(with the meaning search beside it); `same.py` and `calibrate.py` for same-or-new on board edits. Left: the agent hooks on Cognee's own Claude Code plugin (after
reading it), board sync by item rather than by whole dataset, same-or-new for extracted entities through Cascode (Cognee merges by
name today), and a run of the fact check against a live decider.

## Boards in Cognee only (S-253, 2026-12-12)
Everything about a board is in its Cognee dataset (`storage.py`, `graphboard_cognee/board.py`); the folder keeps the
sources and the exports. Files come in only through ingest (`graphboard.py ingest`, and later the ingestion plugins) and
go out through export. Gone: the file store and `store:`, `recall.cognee` (now the top-level `cognee:`), the passage
sync and `/graphboard/v1/index`, ledger segments and `rotate`, `chain: auto` (the chain is on unless `chain: off`), the
old `log.jsonl` reader. Tests keep every board in memory (`boards_in_memory.py`, `storage.in_memory`); the plugin
launcher test runs only when a Cognee answers on 8096. Still files, for later steps: `same.jsonl` (same.py,
`bench/run.py`), `client.yaml`, `material/` and `notes/`. Boards from before were tests (owner: "existing boards don't
matter"): nothing reads an old `board.yaml`, `map.yaml` or `.graphboard/` state.

## Ontology catalogs (S-255, 2026-12-12)
No words of our own: types and relations are to be published terms, picked from a catalog of ontologies. The catalog
is built: `ontologies.yaml` (gist 14.1.0 over BFO 2020 through gistBFO 0.4.0 by default; ORG, FOAF, PROV-O, SKOS,
schema.org 30.1; each pinned by URL and sha256), `graphboard.py ontologies load|search|list`, and
`graphboard_cognee/ontologies.py` (the `gb_ontologies` dataset, each term a node under its IRI). Next, in
`docs/ontology-catalogs-2026-12-12.md`: mappings (step 3), packs as modelers with no words of their own (step 4), the
learner's four decisions (step 5). Search is best scoped to a board's ontologies; schema.org crowds the rest out.
Step 3 (S-256, then S-257): mappings are bridges, Turtle files Cognee reads as they are (OWL axioms where sure, SKOS
mapping properties where not); a load gives each term its `matches` (`graphboard.py ontologies mappings TERM`) and
puts the ontologies and bridges in Cognee's ontology store, which follows the axioms under `ONTOLOGY_REASONING=owl_rl`.
SSSOM was dropped (owner: "keep it simple"). Step 4 (S-257): every pack word names a catalog term (`term`, `match`,
`^` for a property read backwards), packs name their `ontologies`, SOSA joined the catalog, nothing is minted; a
board's own word may wait for the learner to adopt its term. Cognee grounds by local name only, so same-named classes collide (see the doc).
Step 5 (S-258): `learner.py` puts each word with no term, with the catalog's 15 nearest terms, to the Cascode skill
`skills/learner/adopt-term` (`cascode serve`, config `learner:` in graphboard.yaml); a pick waits in Review and the
person's verdict goes back as the outcome; `skills/learner/match-terms` for bridges; same-or-new stays `same.py`.
`bench/terms.py` on the packs' 73 words, held back: the chosen term is among the first 15 found for 67% (Qwen3's query
instruction lifted the first 8 from 32% to 58%); System 1 alone, untrained, picks it for 30% and its confidence does not
yet separate right from wrong. System 2 on the skill was not run: the gateway's NIM answered 429 and it has no route to
the local decider. Next: that run, and the search for relations.

## Packs as dataset schemas (S-254, 2026-12-12)
A save, an ingest and an undo send the board's words to its dataset as Cognee's graph schema (`graphboard.words_spec`,
`storage.set_schema`, route `PUT /graphboard/v1/boards/{name}/schema`; sent only when it changed). NuExtract's graph
step reads it for the dataset being cognified (`extractor.vocabulary`) and drops relations outside it. Item nodes carry
`urn:graphboard:item:<name>` as `ontology_uri` and edges `urn:graphboard:<relation>` as `predicate_uri`, so Cognee's
`/sparql` agrees with `graphboard.py query` on names. `graph/` is written by `export` only; `ingest` takes a FILE.
Left: a cognify into a board dataset with NuExtract running (checked so far with a stand-in server and with the schema
lookup in Cognee's process: the GPU had no room beside the decider), and a measurement of recall's word and link walk
against search over the nodes.

## After renaming the folder
- Claude Code memory is keyed by path. Copy it, NEW being the new folder name:
  `cp -r ~/.claude/projects/-home-pete-Projects-mapkit/memory ~/.claude/projects/-home-pete-Projects-NEW/`
- Tell the harness session: Substrate's `scripts/start.sh` and its `agent-servers.json` name the path.

## The other parts
- **Dual-Process Harness** (`../Dual-Process Harness`): Cascode (formerly s1pair): decisions, calibration, `cascode mcp`. Its session was last
  listed as "Feelings about this project". Rules and cache tiers belong there.
- **Morphogen** (`../Morphogen`, session `morphogen-4b`): the judge; pin 7447696.
  A person marks cells. The owner creates the judge user, `morphogen.local.yaml` and the sandbox image.
- **Substrate**: composes them (`scripts/start.sh`, `repos.yaml` pins); home of the manager (S-239).
- `agent.py` reads `<root>/agent-servers.json` (servers, `allow`, `plugins`). Start: `graphboard.py agent <root>`; the repo
  must have no uncommitted changes.

## Measured (details in docs/principles.md)
- PET: spaCy candidates 0.994 overlap recall; test accuracy: harness span classifier 0.718, System 1 0.676, System 2 0.658.
- Re-DocRED same-or-new: the string rule beats the decision model except on new names; costs 5/2/1 are assumed.
- Data, git-ignored: `bench/data/longmemeval`; `bench/data/pet`, `pet-spacy` and `redocred/` belonged to removed benches and can be deleted.

## Not proven
The agent has never run end to end with a model, nor with Cascode and Morphogen. No Morphogen verdict yet. No recall
benchmark run (`docs/recall-plan.md`). The Tolman-Eichenbaum idea is recalled, not read; its first check is whether a
mention's graph neighbours prevent wrong merges on Re-DocRED.

## How to work with the owner
Ask before downloading. Commit only when asked. Published benchmarks, not our own tests. Small core, modular. Backends only
for an advantage. Only the Decider Flash v1.3 v4-noncausal decision model. Say plainly what is unverified or was wrong.

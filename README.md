# graphboard

> **Being reshaped in place (2026-12-19).** The OpenReplicant re-plan (Substrate's [docs/replan-2026-12-18.md](https://github.com/OpenReplicant/Substrate/blob/main/docs/replan-2026-12-18.md), recorded as S-312 in its DECISIONS.md; where the build stands: [docs/replan-handoff.md](https://github.com/OpenReplicant/Substrate/blob/main/docs/replan-handoff.md)) shrinks graphboard to Cognee plugins, pipelines and packs, with Cognee's UI as the view; its mapping skills move to Morphogen. graphboard as the full app this README describes is kept at the tag `archive/app-1`.

A distro of [Cognee](https://github.com/topoteretes/cognee), the memory engine: plugins in Cognee's own slots, and a
map on top. A **board** is a typed graph of anything (a system, an organisation, an idea) kept as a Cognee dataset,
every item citing the lines it came from, its words terms from published ontologies. Cognee stores, extracts and
searches; graphboard adds what it lacks. In Substrate, `scripts/memory.sh` runs it all and the manager agent loads
graphboard's skills and tools (Substrate S-239, S-246..S-259).

*Current direction, 2026-12-17 (Substrate S-308):* graphboard ships three agents, the system mapper, the blueprint
designer and the catalog researcher, that work in Cognee and export the map, blueprints and catalogs to git in
Morphogen's `morphogen-spec` (Backstage as a second export). Cognee in Substrate's stack is graphboard's. The window and
board environment move to Cascode; the parts below under "Kept until Substrate replaces them" retire.
The export is built: `graphboard.py run FOLDER morphogen` (the software pack's decoder) writes the board as
Morphogen's files, and three skills drive it (`system-mapper`, `blueprint-designer`, `catalog-researcher`).

## Plugins (`graphboard_cognee/`)

They run inside Cognee's process; graphboard itself reaches Cognee only over HTTP (`cognee: URL` in `graphboard.yaml`,
default `http://127.0.0.1:8096`). Each is off until named:

    PYTHONPATH=/path/to/graphboard python -m graphboard_cognee.server --port 8096 [--extractor nuextract] [--cascode URL]

| Plugin | Cognee slot | What it does |
|---|---|---|
| `extractor.py` | graph extraction | NuExtract 2.0 under the quote rule: an entity, or both ends of a relation, must appear in the text |
| `factcheck.py` | after extraction | each relation to Cascode (`skills/factcheck`); a confident `drop_fact` removes it |
| `board.py`, `server.py` | API routes | a board's state beside its graph (review queue, undo, ledger, window); indexing a board without model calls |
| `ontologies.py` | ontology | the catalog of ontologies and their bridges, in the Turtle Cognee reads |

## What the map adds

- **Quotes and checks:** `check` says whether each quote is where it says, references resolve, what is open.
- **Review and undo:** `approve: review|add|auto` per board; an agent's change the setting does not allow waits in Review.
- **Ledger:** every operation, who did it, hash-chained; `ledger --verify` replays it onto an empty board.
- **Words are catalog terms** (`ontologies.yaml`, S-255): gist over BFO by default, with ORG, FOAF, PROV-O, SKOS,
  SOSA and schema.org. Packs (`general`, `software`, `business`, ...) name a term for each type and relation; nothing
  is minted. `docs/ontology-catalogs-2026-12-12.md`.
- **The learner** (`learner.py`): a board's own words with no term are put to Cascode's `skills/learner/adopt-term`
  with the nearest catalog terms; the pick waits in Review, and the person's verdict is the decision's outcome.
  `learner: {adopt-term: URL, match-terms: URL}` in `graphboard.yaml`; measured by `bench/terms.py`.
- **Over the graph:** `find`, `context`, `impact`, `rollup`, SPARQL `query`, registered `answer`s; the design module
  (slots, options, parameters, ports: `candidates`, `connections`); the agent module's `window` (what one agent sees
  under a budget).
- **MCP:** `mcp_server.py FOLDER` serves a board (stdio, or `--http HOST:PORT`); its tools are listed in the file.

## Commands

    ./graphboard.py new "Name" --pack general|software|business
    ./graphboard.py check|note|fetch|edit|review|undo|ledger FOLDER ...
    ./graphboard.py find|context|impact|query|export|render FOLDER ...
    ./graphboard.py ontologies load|search|mappings ...
    ./graphboard.py learn FOLDER            # or: learn match A B
    ./graphboard.py --help                  # everything else
    ./test.sh                               # offline, from the local package cache; needs uv

A board's folder keeps what it cites (`client.yaml`, `material/`, `notes/`) and its exports; the board itself is in
Cognee. Some tests import Cascode from `../Dual-Process Harness` (or `CASCODE=<folder>`).

## Kept until Substrate replaces them

The dashboard and chat (`graphboard.py serve`), the `agent` command, the local-model mind (`local.py`), the Claude
Code plugin (`--plugin-dir`), recall by words and links (`recall.py`), same-or-new (`same.py`, `calibrate`), and the
business prospecting skills. Their usage is in each file's docstring.

## Docs

`HANDOFF.md` (state), `docs/principles.md`, `docs/theory.md` (the ideas), `docs/distro-check-2026-12-12.md` (what
Cognee replaced), `docs/ontology-catalogs-2026-12-12.md`. History is in git and in Substrate's
`DECISIONS.md`.

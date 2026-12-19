# graphboard

> **Being reshaped in place (2026-12-19).** The OpenReplicant re-plan (Substrate's [docs/replan-2026-12-18.md](https://github.com/OpenReplicant/Substrate/blob/main/docs/replan-2026-12-18.md), recorded as S-312 in its DECISIONS.md; where the build stands: [docs/replan-handoff.md](https://github.com/OpenReplicant/Substrate/blob/main/docs/replan-handoff.md)) shrinks graphboard to what plugs into Cognee: plugins, pipelines and packs, with Cognee's UI as the view; its mapping skills move to Morphogen. The Claude Code plugin, the `agent` command, the local-model bench and the Cascode environment are removed and kept at the tag `archive/app-2`; the full app before that is at `archive/app-1`.

A distro of [Cognee](https://github.com/topoteretes/cognee), the memory engine: plugins in Cognee's own slots, and a
map on top. A **board** is a typed graph of anything (a system, an organisation, an idea) kept as a Cognee dataset,
every item citing the lines it came from, its words terms from published ontologies. Cognee stores, extracts and
searches; graphboard adds what it lacks. In Substrate, compose builds Cognee with the plugins in `graphboard_cognee/`
at the commit `repos.yaml` pins (Substrate S-246..S-259, S-322); Python is right here, because Cognee is Python.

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
Cognee. Two tests (the calibration fit, and the concepts board's quotes) use Cascode's old Python from
`../Dual-Process Harness` (or `CASCODE=<folder>`); Cascode is dropping its Python.

## Kept until Cognee's UI and the re-plan's packs replace them

The dashboard, chat and content screen (`graphboard.py serve`; `dashboard.py`, `chat.py`, `cms.py`), the local-model
mind (`local.py`), the MCP server (`mcp_server.py`), the window and the board as an environment (`window.py`,
`boardenv.py`), recall by words and links (`recall.py`), same-or-new (`same.py`, `calibrate`), and the mapping and
prospecting skills. Their usage is in each file's docstring.

## Docs

`HANDOFF.md` (state), `docs/principles.md`, `docs/theory.md` (the ideas), `docs/distro-check-2026-12-12.md` (what
Cognee replaced), `docs/ontology-catalogs-2026-12-12.md`. History is in git and in Substrate's
`DECISIONS.md`.

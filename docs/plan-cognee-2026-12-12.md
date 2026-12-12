# graphboard on Cognee: what moves, what stays, what goes (plan, 2026-12-12)

Substrate S-246 (the owner, 2026-12-12): Cognee is the memory engine; graphboard becomes plugins on it and the map
you can check. The comparison behind it: `docs/comparison-graphiti-cognee-2026-12-12.md`. Cognee's parts, steps,
slots and options are mapped on the board `~/Clients/cognee`, each citing its line in the checkout `~/Projects/cognee`
(21d8e0f).

## The principle

**Cognee holds the bulk memory**: everything said and ingested, cheap to search, rebuilt from its sources if lost.
**graphboard's boards hold the checked originals**: cited, approved, in the ledger. Something moves from Cognee onto a
board only by proposal and approval, as a candidate becomes code only by a verdict. So: port what makes memory
trustworthy, keep what makes the map, drop what Cognee or Substrate already does. Plugins meet Cognee through its
extension points and its HTTP or MCP interface, run as their own processes; graphboard never imports Cognee.

## Port: plugins on Cognee

| From graphboard | Becomes | Cognee's slot (on the board) | Lines |
|---|---|---|---|
| `extract.py`, `calibrate.py`, `policy/`: extraction that can say "ask" (GLiNER proposes, Cascode's decision model decides, calibration sets yes / no / ask) | an extraction task | `cognify` steps, `llm-provider` | 540 + policy |
| quote checks (`verify` in `graphboard.py`), fingerprints (`sources.py`) | a check where data points are written: a fact whose quote is not in its chunk is refused | `step-add-data-points` | ~200 |
| `same.py`: new, or one we hold? | an entity-matching option at ingest (Cognee's own deduplication to be read first) | `cognify` steps | 199 |
| `history.py`: the old value kept with the day it stopped | facts with a validity window | (none yet: Cognee's weak spot) | 65 |
| `answers.py`, `sealing.py`: typed questions answered by a query | a retriever | `retriever` | 227 |
| `window.py`, `packs/agent`: what one agent sees, under a budget | the context assembler over Cognee's retrievers | `retriever` | 594 + scripts |
| approval of what is learned | an improve stage: distilled lessons become proposals a person reviews | `improve-stage` | (new, on `approval.py`) |

## Keep: the map you can check

The board format and core (`graphboard.py`: build, check, edit), packs; `approval.py`, `ledger.py`, `reshape.py`,
questions and gaps, and promotion from Cognee to a board; the design module (`compat.py`, `expr.py`); `selfmap.py`;
the experience pack and boards as environments (`boardenv.py`, `cascode_board.py`); `graph.py` (SPARQL, Turtle and
Backstage exports); `mcp_server.py`, `cms.py`, `views/`; `bench/longmemeval.py`, the trial's harness.

## Drop, and when

| Module | Replaced by | When |
|---|---|---|
| `local.py`, `providers.py`, the `instance` and `gateway` commands (319) | Substrate's gateway (S-224) | now |
| `recall.py` (345), `bench/recall*` | Cognee's retrievers | after the trial; `window.py`, `board.py`, `local.py` and `engine.py` call it, so switch them first |
| `engine.py`, `enginewire.py` (303) | Cognee's stores | after the engine contract is settled with Cascode: its `core/store.py` calls this engine over HTTP |
| `dashboard.py`, `chat.py` (668) | Substrate's desktop (S-236) | once the desktop shows boards and their Review page |
| `agent.py` (146) | the manager (S-239) | once it exists; `start.sh` launches `graphboard.py agent` until then |

About 1,800 lines go in time, with their tests; about 1,500 move into plugins.

## The UI

Cognee ships a Next.js 16 / React 19 app (`cognee-frontend`, `cognee-cli -ui`) for datasets, ingestion, graph
browsing, ontologies, sessions, skills and notebooks; it also carries cloud, billing and tenant modules and four
analytics services (PostHog, Segment, Plausible, Contentsquare). Proposal:

- **Use Cognee's app as it is, launched from the desktop**, for the engine's own work (datasets, ingestion, browsing
  the bulk graph). No work for us; the desktop launches other UIs (the owner's preference). Its analytics must be
  off or blocked first: the Python side honours `TELEMETRY_DISABLED`; the front end's switches are still to be read.
- **Build only what Cognee has no screen for**, as small views in the desktop (MCP Apps, the stack the owner prefers:
  Alpine.js, Caddy, PostgREST where data is plain): the Review queue (proposals from Cognee waiting to become board
  items), a claim with its quote and source line, and the design module's slots with fits / fails / unknown.
  `views/board.html` and `cms.py` are the starting point. Not forking Cognee's app keeps us off its release cycle.

## Order

1. **The trial** (S-246 (d)): Cognee on Substrate's stack, run through `bench/longmemeval.py` against BM25. Arms
   without a model first (Cognee's chunk retrievers: embeddings, BM25), then with graph extraction on a Nemotron
   model through the gateway, on 20 questions.
2. Drop `local.py` and `providers.py`.
3. Port calibrated extraction and quote checks; measure Cognee with and without them on the same questions.
4. Switch the window to Cognee's retrievers; drop `recall.py`.
5. Settle the engine contract with Cascode; drop graphboard's engine.
6. The Review view in the desktop; then drop the dashboard. Drop `agent.py` when the manager exists.

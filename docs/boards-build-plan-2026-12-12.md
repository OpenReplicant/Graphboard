# Boards: build plan (2026-12-12)

The gap analysis and build order for [`boards-design-2026-12-11.md`](boards-design-2026-12-11.md), split out of it on
2026-12-12 so the design and the plan can change separately. Section numbers below refer to the design.

## Graphboard as it is, against the design

### What exists

| Piece | Exists as | CLI | MCP | HTTP | UI |
|---|---|---|---|---|---|
| Claims with evidence | items, evidence lines, `proof`, `link_fields`, `was:` | `edit`, `check` | `edit`, `remember` | `POST /c/<b>/act` | Items, item page |
| Stale claims | `sources.py` fingerprints | `watch` | (through `edit`) | | Items note, Sources |
| Decisions | `approval.py`, `.graphboard/log.jsonl`, undo | `review`, `undo` | (waits in queue) | `POST /c/<b>/review` | Review |
| A board's own ontology | `ontology:` in `board.yaml`; `rename`, `merge`, `retype` | `edit` | `edit` | | Types, item page |
| Standard terms | `term:` on types; Turtle export with prefixes | `export`, `query` | `query` | | Types ("Standard term") |
| Slots and options | `packs/design`, `compat.py` | `candidates`, `connections` | `candidates`, `connections` | | design section |
| Window, roughly | `recall.py`, `context`, the session and prompt hooks | `context` | `recall`, `context`, `overview` | | |
| Observers, processors | pack tools; `watch` for sources | `tools`, `run`, `watch` | `pack_tools`, `run_tool` | | Tools |
| Learned effects of actions | `experience` pack (`traces`, `learn`, `score`) | `run` | `run_tool` | | |
| A decision wire | `answers.py` | `answer` | `answer` | `POST /c/<b>/v1/systemone` | |
| Graph operations | `engine.py` (files, Postgres) | | | `POST /engine/<g>/v1/<op>` | |
| Hypotheses | memory pack `hypothesis`, `tests` | | `remember` | | |
| Sealing | `sealing.py` | | | | |
| SSSOM mappings | `packs/business/ontology/mappings.sssom.tsv` (carried, unused) | | | | |

### What is missing

| Piece | Missing | Where it goes |
|---|---|---|
| Ledger | observations are not recorded; no `cause`, `agent`, `activity`; no chain; no replay check | `approval.log` becomes `ledger.append`; `storage.py` gains it |
| Core anchors | `core.yaml` has two relations and no anchors; no `is:` on pack types | `core.yaml`, packs, `map_vocabulary` |
| Parameters | `speaks`, `actors`, `actions`, `keeps` do not exist; settings are spread over `client.yaml` keys | `settings.yaml`, renamed from `client.yaml` |
| Mappings as claims | the SSSOM file is not read | a `mappings` module |
| Several claims on one field | a change replaces the value; disagreement cannot be held | the list form in `board.py`, `check`, `recall` |
| Archive, forget, summarize, restore | only `undo` and `was:` | `board.py` operations |
| The `agent` pack | no card; `goal`, `action` and `rule` are spread over the memory and experience packs | `packs/agent` |
| Window | no budget, no pinned or salience, no per-agent window, no `see` record | `window.py` over `recall.py` |
| Actions | no action items that run; no `act`; no adapters that change a source | `actions` module, `board.act` |
| Cascode environment | a board cannot be observed and acted on as an environment | an MCP `observe`/`execute` pair, as `cascode/envs/mcp.py` reads |
| Actors and `allowed` | approval covers writes by mode, not by agent; nothing covers reads | `board.allowed` |
| Actor identity | MCP over HTTP has no authentication; nothing binds a caller to an actor | `--actor` for stdio, keys for HTTP, `people:` in `graphboard.yaml` |
| One writer | `storage.py` replaces `board.yaml` atomically but takes no lock; two writers can lose a change | a write lock, `based_on`, `stale` refusals in the board interface |
| Ledger rotation | one `log.jsonl` that only grows | segments, `see` segments, optional compaction |
| Triggers and depth | `watch` is one step; observers of the board do not exist | `watch` grows `on:` |
| Adapters | folders and git only; no database, API or board-to-board adapter | adapters in packs |
| Backstage | no encoder, no decoder | `packs/software` |
| Settings with defaults | each choice is fixed in code; `graphboard.yaml` holds only `store`, `same`, `recall` | `graphboard.yaml`, board settings |
| Ontology catalog and discovery | the shared catalog board exists; no ontologies on it, no licence filter, no registry search | the catalog board, a discovery adapter |
| Top level | the dashboard lists boards only | Ontologies, Actors, Boards, one Review |

## What to build first, in order, with acceptance criteria

Each step leaves the tests passing (`./test.sh`) and is useful alone. A step is done when its criteria hold, not when its
code exists.

1. **A thin slice, end to end, on the memory board.** The ledger (`observe`, `decide` and `see` lines with `agent`,
   `activity`, `cause` and `based_on`; `undo` through it; rotation; the chain left off), one writer per board under a
   lock, the window (a budget in claims, pinned claims, ranking over `recall.py`, untrusted claims marked, the `see`
   line), and the `agent` pack's card with `goal`, `task` and two actions (`note`, `ask`), served through Cascode's
   environment adapter: an MCP `observe`/`execute` pair, as `cascode/envs/mcp.py` reads, with the actor fixed by
   `--actor`. CLI `ledger` and `window`. This is `architecture.md` step 2 plus the smallest window that uses it.
   Done when:
   - a Cascode cascade drives the memory board through `observe`/`execute` for a whole episode, and every turn has its
     `see` line and every change its ledger line;
   - replaying the ledger onto an empty board gives `board.yaml` back;
   - two writers racing on one field: one change lands, the other is refused as `stale`, nothing is lost (a test);
   - **the window beats plain recall** at the same budget on a memory benchmark: LoCoMo first, then LongMemEval's S
     setting, as `recall-plan.md` orders them. Both are named from the catalog seed (`catalogs/seed`), whose entries
     come from web search summaries, so their sizes, licences and scoring are not yet checked; check them before the
     run. The comparison is a Morphogen cell, with plain `recall` as the base and the window as the candidate, scored
     outside the candidate on questions it cannot read; the step passes only on the judge's verdict, and an A/A run
     (plain recall against itself) must not pass. If the window does not beat recall, the step is not done and the
     window's ranking is what changes.
2. **Core anchors and `speaks`.** `core.yaml` with the six anchors and the shared relations; `is:` on the existing
   packs' types; `check` lists unanchored words and unused vocabularies. No item changes type. Done when every type in
   the shipped packs has an `is:`, the example boards load unchanged, and `check` names each unanchored word once.
3. **Archive, restore, summarize, forget.** Who may do which, by reversibility and by what an agent may write;
   proposed forgets and proposed retention rules in Review; the Archive section; History with forgotten stubs;
   optional `see` compaction. Done when: archive then restore gives the same board; a forget leaves a stub and
   `--verify` still passes; an agent's archive of a pinned claim or another agent's goal is refused (a test); an agent
   cannot erase.
4. **Actions.** Action items with params, a SPARQL `ask` precondition and `select` candidates, and `effects`; `act`
   with approval by risk and `decides.actions`; predicted against observed; adapters that change a source. The Actions
   section. Done when the kitchen example's `book` waits for approval, runs only when its ASK holds, and records
   predicted against observed effects in the ledger.
5. **Agents.** Participants, `allowed` per agent for reads and writes, keys for MCP over HTTP, `scores:`, triggers
   with a depth limit, per-agent windows, tasks with `takenBy`, several claims on one field and their resolution. The
   Agents and Window sections. Multi-agent boards work from here. Done when: a call without a key, or with one
   agent's key naming another, is refused (a red-team test); a second taker of a task is refused; two agents' disputed
   claims sit side by side until a decision; a trigger chain stops at its depth.
6. **Adapters and Backstage.** The `board:` locator, one database adapter (Postgres, read only), the Backstage
   vocabulary, encoder and export for Morphogen. Done when a Backstage catalog round-trips through a board with no
   loss Morphogen's loader notices, and the Postgres adapter writes nothing to its source.
7. **Mappings as claims.** Read the business pack's SSSOM file, `exactMatch` across inference, a mappings board between
   two boards that share data. Done when a query across two boards finds items joined only by an `exactMatch`, and a
   `closeMatch` does not join them.
8. **The top level.** `settings.yaml` in place of `client.yaml` (old folders keep working, with a `deprecations.md`
   row); the settings table with instance defaults and board overrides; the actors board as a view built from board
   settings and the ledger; the ontology catalog with the licence filter, the instance's upper mapping (BFO 2020 by
   default), and one discovery adapter (Linked Open Vocabularies first, once its terms are checked); the Ontologies,
   Actors and Boards areas with one Review queue. Done when an old `client.yaml` folder opens unchanged, an edit in
   the Actors area lands in the right settings file, and the catalog hides an ontology whose licence the filter
   excludes.

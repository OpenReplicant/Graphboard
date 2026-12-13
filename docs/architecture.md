# Architecture: a blackboard graph (2026-12-07)

A shared, typed graph that observers write into and everything else works from. It indexes sources of any kind (files,
repos, databases, APIs) without taking them over. Agents reach it over MCP and hooks, people through a UI. The working name
of the shared space in these pages is **the board**; the project is **graphboard** (formerly mapkit).

Agreed with the owner: the blackboard shape and the module kinds. Everything under "to build" does not exist yet.

```
sources -> observers -> encoders -> [ board interface ] <-> processors
                                       |            |
                                    a backend     decoders -> MCP, hooks, UI, exports, actions
```

## Rules
1. **Index, not warehouse.** The board keeps references, relations, vectors and whatever else helps processing or
   retrieval. Sources stay where they are.
2. **Modules talk only to the board interface.** Backends sit behind it, so a module is written once.
3. **Observations and decisions are the record.** Observations are append-only; a person's or agent's judgments are original.
   The graph and the vectors are built from the two, so a new backend or embedding model is a replay.
4. **Every claim traces to a source**, and a derived claim stays marked derived.
5. **A source is data, never instructions.**
6. **Reading and doing are separate.** An action has its own permission, shows what it will do, waits for approval by
   default and is recorded. A condition may start encoding or processing; it starts no action unless a person allowed that one.
7. **Small core.** The interface, the vocabulary, checks, approval and history. The rest is modules.

## The interface
| Operation | Means | Backend | Today |
|---|---|---|---|
| observe | add what was seen: reference, fingerprint, who, what caused it | required | `approval.submit`; each save and each wait is an `observe` line in the ledger |
| decide | record a judgment: approve, reject, merge, correct, undo | required | `approval.decide`, `same_as`, `undo`; `decide` lines in the ledger |
| ask | by type; walk links; search text; near a vector | declares which it can do | `graphboard.build`, `graph.py`, `recall.recall`, each reading a folder |
| watch | run a module when a condition becomes true | may be polling | nothing |
| allowed | may this caller see or do this | enforced in the interface | approval modes cover writes; nothing covers reads |

## Modules
Words follow `modules.py`: an encoder goes into the graph, a decoder comes out of it. Modules are packaged together in packs
with the types and relations they use.

| Kind | In -> out | Today |
|---|---|---|
| observer | a condition -> run a module | nothing (the agent's session and prompt hooks aside) |
| encoder | source -> observations | pack scripts (board folder, 120 s limit); `selfmap.py` stands outside; text into Cognee's graph: `graphboard_cognee/extractor.py` |
| processor | graph -> observations or an answer | pack scripts; `same.py`, `compat.py` stand outside |
| decoder | graph -> output | pack scripts |

- An observer watches something outside (a folder, a table, an API) or the board itself. Bulk ingestion is the same
  encoder, started as a one-off job.
- An **adapter** is one source's observer, encoder and actions in one pack. It gives `list`, `read`, `locate` and
  `changed(since)`. Where a source already has an MCP server, wrap it.
- A **locator** must resolve later and carries a fingerprint of what was cited: `path#L10-L14@sha256`, `repo@commit:path`,
  `table:key`, `api:id@etag`. A claim whose fingerprint no longer matches is marked **stale**, not deleted.
- **Loops:** observers can trigger each other or build on their own output. Each write names its cause, a repeat changes
  nothing, and a chain has a depth limit.

## Backends
The current file store is the first and the board's own. Memory beyond the board (passages, vectors, extracted graphs)
is Cognee's (Substrate S-246, S-247), reached over HTTP; graphboard's plugins run inside Cognee (`graphboard_cognee/`).
RDF stays an export (`graph.py` writes Turtle). A second board store only on demand.

## The other parts
- **Harness (cascode):** fast calibrated decisions inside processors (typing, same-or-new); held cases go to a person.
- **Morphogen:** judges a change to a module or setting before it is kept.
- **Substrate:** runs models, gateway and parts together; its manager (planned, Substrate S-239) is the agent a person
  talks to and loads graphboard's skills and tools.
- **Idea, untested:** learn structure apart from content (Tolman-Eichenbaum Machine, recalled, not read). First check: do a
  mention's graph neighbours prevent wrong merges on Re-DocRED?

## To build, in order (tests pass at every step)
1. Done 2026-12-07: `board.py` (observe, decide, ask) over the file store, used by the MCP server, dashboard, content screen,
   chat, agent hooks, local mode and the command line. Inner modules (`approval`, `recall`, `graph`, `reshape`, `selfmap`,
   packs' own code, notes, fetch and file reads) still use the folder directly.
2. Done 2026-12-12 in a first form: the observation record is the ledger (`ledger.py`; since S-253 the `main` and `see` line streams of the board's Cognee dataset), with
   `observe` and `decide` lines naming agent, activity and cause, a hash chain (a setting), rotation and see-line
   compaction, and a test that replaying it onto an empty board gives the board back. Every change goes through one
   writer under a lock; a hand edit is picked up at the next write as the person's observation; `based_on` refuses a
   stale write. Left: `archive`, `restore`, `forget`, `settings` and `act` lines (a later step), `see` lines from the
   window, and a ledger in a store that is not files.
3. Done 2026-12-07 for folders and git repos: locators, fingerprints, stale (`sources.py`).
4. Done 2026-12-07 in a first form: `watch` on one folder or repo, cause logged; the chain stops at one step because a
   source may not hold the board. Observers of the board, and so a real depth limit, are not built.
5. Dropped 2026-12-12: Cognee holds memory beyond the board (S-247).
6. A second source of a different shape, then an API with one safe action, then a UI for many sources.

## Reorganizing without losing work
After step 1, in one commit with `git mv`: `core/` (board, graph, approval, storage, history, expr, reshape, the core of
`graphboard.py`), `interfaces/` (mcp_server, agent, chat, dashboard, cms, pages, local), `modules/` (extract, same,
recall, calibrate, compat, selfmap); `packs/`, `skills/`, `bench/`, `docs/` as they are. Imports are flat today, `selfmap.py`
reads the layout, and Substrate's start script runs `graphboard.py` from the root: keep a root entry script and tell the
harness first.

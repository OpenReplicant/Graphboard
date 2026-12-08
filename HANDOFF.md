# Handoff, 2026-12-07 (written for a fresh session)

Short current state. Design: `docs/architecture.md` (read it). Measured results and lasting ideas: `docs/principles.md`.
Interfaces with the other parts: `docs/interface.md` (its owner-decision list is stale). `docs/diary-2026-12.md` is history only.

## What this is
**graphboard** (was mapkit): a blackboard graph. A shared, typed index over sources that stay where they live; observers,
encoders, processors and decoders work from it; agents come in over MCP and hooks, people through a UI. Today it is still
mostly the map tool it grew from: one folder per map, cited items, checks, approval, dashboard, agent mode.
`board.py` is the interface to the shared space. "Nexus" names nothing; it describes sources converging.
It replaces the old Knowledge Kernel in Substrate. Apache-2.0 (LICENSE still has the owner-name placeholder).

## State
- Branch `general-graph-map`, no remote, nothing pushed. `./test.sh`: 99 pass. Last commit `9756ee9`.
- The owner is renaming the folder (it was `~/Projects/mapkit`) and will set up the GitHub repo when it is time, keeping
  history; `OpenReplicant/kernel` is to be archived, not overwritten.
- `board.py` covers the MCP server, interfaces and command line. `approval`, `recall`, `graph`, `reshape`, `selfmap`, pack
  scripts, notes, fetch and file reads still use the map folder directly.

## Waiting: requests from the harness (2026-12-07)
The Dual-Process Harness session asked for four things, most valuable first: edge properties (`fields` on
`edges.jsonl`), the experience pack's learned rules written as `transition` edges with counts, an embeddings sidecar,
and a SPARQL query answering in the decision wire's shape. Read `docs/harness-requests-2026-12-07.md` and raise it with
the owner; nothing is agreed or built.

## Next (proposed to the owner, not yet agreed)
One thin path before the observation record, because it makes this the thing described:
1. a locator for a file in an outside folder or git repo, with a fingerprint;
2. an encoder that reads it without copying;
3. a watcher that notices change, with cause and depth limit;
4. stale claims shown on the content screen.
Proposed first source: graphboard's own repo (`selfmap.py` reads it already). Then the order in `docs/architecture.md`:
observation record (open: a hand edit of `map.yaml` becomes an observation, proposed), pack scripts get the board instead of
the folder, one set of module kinds, Postgres as a second backend, `allowed`, actions. Rewrite the README opening.

## After renaming the folder
- Claude Code memory is keyed by path. Copy it, NEW being the new folder name:
  `cp -r ~/.claude/projects/-home-pete-Projects-mapkit/memory ~/.claude/projects/-home-pete-Projects-NEW/`
- `.mcp.json` and `CLAUDE.md` in maps under `~/Clients` name the old path (`self/` is rebuilt by the agent; check the others).
- `.venv-extract` may need remaking if its scripts fail.
- Tell the harness session: Substrate's `scripts/start.sh` and its `agent-servers.json` name the path.
- `order-desk-world` and `babyai-world` in `~/Clients` still have `.mapkit/`; rename to `.graphboard/` to keep their queue,
  log and undo.

## The other parts
- **Dual-Process Harness** (`../Dual-Process Harness`): s1pair decisions, calibration, `s1pair mcp`. Its session was last
  listed as "Feelings about this project". Rules and cache tiers belong there.
- **Morphogen** (`../Morphogen`, session `morphogen-4b`): the judge; pin 7447696. Draft PET cell: `docs/morphogen-cell-draft.md`.
  A person marks cells. The owner creates the judge user, `morphogen.local.yaml` and the sandbox image.
- **Substrate**: composes them. Its start script was not committed when last heard.
- `agent.py` reads `<root>/agent-servers.json` (servers, `allow`, `plugins`). Start: `graphboard.py agent <root>`; the repo
  must have no uncommitted changes.

## Measured (details in docs/principles.md)
- PET: spaCy candidates 0.994 overlap recall; test accuracy: harness span classifier 0.718, System 1 0.676, System 2 0.658.
- Re-DocRED same-or-new: the string rule beats the decision model except on new names; costs 5/2/1 are assumed.
- Data, git-ignored: `bench/data/pet`, `pet-spacy`, `redocred/dev_revised.json`.

## Not proven
The agent has never run end to end with a model, nor with s1pair and Morphogen. No Morphogen verdict yet. No recall
benchmark run (`docs/recall-plan.md`). The Tolman-Eichenbaum idea is recalled, not read; its first check is whether a
mention's graph neighbours prevent wrong merges on Re-DocRED.

## How to work with the owner
Ask before downloading. Commit only when asked. Published benchmarks, not our own tests. Small core, modular. Backends only
for an advantage. Only the Decider Flash v1.3 v4-noncausal decision model. Say plainly what is unverified or was wrong.

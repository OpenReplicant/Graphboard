# Handoff, 2026-12-07

Short current state. The old layered diary is `docs/diary-2026-12.md` (history only; where it disagrees, this file holds).
Lasting ideas and measured results: `docs/principles.md`. Interfaces with the other parts: `docs/interface.md`.

## What this is
A typed graph with cited sources: one folder per map, checks, MCP server, dashboard, agent mode. Named **graphboard** (formerly mapkit; the owner's choice,
2026-12-07; the checkout folder is still `~/Projects/mapkit`). It is to become the knowledge kernel in Substrate, replacing `OpenReplicant/kernel`
(to be archived). Licence Apache-2.0. Branch `general-graph-map`, no remote, nothing pushed; the owner makes the new repo
and keeps the history. `./test.sh`: 98 pass.

## Parts and who owns what
- **Dual-Process Harness** (`../Dual-Process Harness`, s1pair) with the skills standard (`../system1-skills`): decisions,
  calibration (`refit`), cascade of cache, rules, System 1, System 2. Rules and cache tiers live there, not here.
- **Morphogen** (`../Morphogen`, pin 7447696): the judge. Cells are `spec.morphogen` in a Backstage `catalog-info.yaml`; a
  person marks them. Draft cell for PET: `docs/morphogen-cell-draft.md`.
- **Substrate** composes them. `agent.py` reads `<root>/agent-servers.json` (extra MCP servers, `allow` list of tools that
  run unasked, `plugins` folders) so the harness's `s1pair mcp` and Morphogen join the agent. Start: `graphboard.py agent <root>`.
  The graphboard repo must have no uncommitted changes (the agent's workspace check).

## Measured so far (details in docs/principles.md)
- PET (Actor/Activity/Activity Data, 28 dev / 17 test documents): spaCy candidates reach 0.994 overlap recall. The
  harness's span classifier gets 0.718 on test, System 1 0.676, System 2 alone 0.658. The dev to test shift is real.
- Same-or-new on Re-DocRED: the string rule beats the decision model except on new names; embeddings do not help under
  cost 5/2/1, which is an assumption; the missed-link cost is unmeasured.
- Recall benchmarks (LongMemEval, LoCoMo, MemoryAgentBench): planned in `docs/recall-plan.md`, nothing downloaded or run.

## Not proven
- The agent and chat have never run end to end with a model, nor with `s1pair` and Morphogen loaded together.
- No Morphogen verdict has been run on PET. `policy/` for the cell does not exist yet.
- The shift-aware gate is open on the harness side.

## Next
1. Owner: create the repo (keep history); archive `kernel`; create the judge user, the three PET
   directories outside the repo, and a digest-pinned sandbox image.
2. Build `policy/` for the PET cell on the spaCy corpus; one verdict, expected to fail on test.
3. Read the LoCoMo and LongMemEval papers; ask before downloading.
4. CHANGELOG entries per tag; README opening; `docs/interface.md` owner-decision list is stale.

## How to work with the owner
Ask before downloading. Commit only when asked. Use published benchmarks, not our own tests. Keep the core small and modular.
Correct mistakes plainly in `docs/principles.md`. The decision model is only Decider Flash v1.3 v4-noncausal.

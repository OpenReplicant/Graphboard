# Changelog

## Unreleased (2026-12-07)
- Skill `concepts`: learn concepts through the memory board as hypotheses (gap, template, test, record, revise), with the rules for recalled versus supported and for superseding.
- Memory pack: a `hypothesis` type (a belief: title is the statement; fields `status` proposed/supported/refuted/superseded, `confidence` 0 to 1, `date`; evidence cites the source) and a `tests` relation (from the observation or result to the belief it bears on). `packs/memory/pack.py` reports as gaps: a missing or unknown status, a bad confidence, no date, `supported` on recalled evidence alone with nothing testing it, and `superseded` with nothing superseding it. Seed beliefs (System One decision model, Cascode, Morphogen, Substrate) in `examples/concepts`, citing the Cascode repo through a named source.
- Claude Code plugin: `.claude-plugin/plugin.json` (skills, MCP server `memory`), `hooks/hooks.json` (SessionStart memory summary, UserPromptSubmit saves the user's words as a note), `scripts/plugin.sh`. The board is `$GRAPHBOARD_ROOT/memory` (default `~/.graphboard/memory`), made on first use with `approve: add`; `graphboard.py memory ROOT` makes and prints it. Install with `claude --plugin-dir <this folder>`.
- Cascode is optional: `calibrate.py` imports `cascode.calibration.fit` when a line is first fitted (`needed`, `bound`, `wilson_upper`, `widest`), not at import, so graphboard, its MCP server and the agent run without it. Fitting without it raises an error naming Cascode and `PYTHONPATH`. Supply it with `PYTHONPATH=<Cascode folder>` (`./test.sh` uses `$CASCODE`, default `../Dual-Process Harness`). A test imports the main modules with Cascode blocked.
- Calibration: the method (isotonic curve, Wilson bound, widest region) is imported from Cascode (`cascode.calibration.fit`), not copied; `calibrate.py` keeps the decision record and the lines file. `test.sh` puts `../Dual-Process Harness` (or `$CASCODE`) on the path; anything that runs `calibrate`, `same` or `extract` needs Cascode importable (Substrate sets the pinned Cascode on `PYTHONPATH`; `cascode.calibration.fit` needs no other package).
- The engine over HTTP: `POST /engine/<graph>/v1/<op>` (`enginewire.py`): node, get, edge, count, neighbours, ancestors, vector, nearest. New engine operations `get_node` and `ancestors` (a situation's parents, nearest first; a cycle ends). The reference engine is kept in files under the root; Postgres when `GRAPHBOARD_PG` is set (its `get_node` and `ancestors` are written but not yet run against a database).
- A graph instance is now a board (was map); `board.yaml`, with old `map.yaml` folders still read.
- `sealed: true`: a graph and requests to it may not name evaluation material. Fixed: the agent's memory map on a folder holding only skills; a second agent folder.
- Fields on links; learned transitions as links with counts; graph engine operations (Postgres + pgvector);
  registered queries answering on the decision wire; outside sources cited in place, `watch`, stale claims.
- `board.py`: the first slice of the board interface (observe, decide, ask) over the file store; the MCP server, interfaces and command line use it.
- Renamed mapkit to graphboard: `graphboard.py`, `ROOT/graphboard.yaml`, `.graphboard/` state, MCP server `graphboard`, `GRAPHBOARD_NO_WEB`.
- Agent: optional `agent-servers.json` adds MCP servers, allowed tools and plugin folders to the launch.
- Docs: draft Morphogen cell for the PET replay policy; short HANDOFF; old diary moved to `docs/diary-2026-12.md`.
- Bench: PET (spaCy candidates, replay policies, score per document), Re-DocRED same-or-new, results in `docs/principles.md`.
- Licence: Apache-2.0.

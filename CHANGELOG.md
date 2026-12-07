# Changelog

## Unreleased (2026-12-07)
- `board.py`: the first slice of the board interface (observe, decide, ask) over the file store; the MCP server, interfaces and command line use it.
- Renamed mapkit to graphboard: `graphboard.py`, `ROOT/graphboard.yaml`, `.graphboard/` state, MCP server `graphboard`, `GRAPHBOARD_NO_WEB`.
- Agent: optional `agent-servers.json` adds MCP servers, allowed tools and plugin folders to the launch.
- Docs: draft Morphogen cell for the PET replay policy; short HANDOFF; old diary moved to `docs/diary-2026-12.md`.
- Bench: PET (spaCy candidates, replay policies, score per document), Re-DocRED same-or-new, results in `docs/principles.md`.
- Licence: Apache-2.0.

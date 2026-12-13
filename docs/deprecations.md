# Deprecations (2026-12-08)

Old names still around after the move to **board**. Use the new word in anything new; remove an old one when its
condition is met. "Map" as a verb ("what would you like to map?") is not deprecated.

| Old | Now | Still works? | Remove when |
|---|---|---|---|
| "map" (a graph instance) | board | wording changed | done |
| `map.yaml`, `board.yaml` | the board's Cognee dataset (S-253) | `ingest` reads either once; nothing writes them but `export` (`graph/board.yaml`) | the harness re-pins `graph/map.yaml` first |
| `/c/<name>/map`, `map.json`, the `map` event, `map.html`, `.gitignore` entry | graph / board | yes, unchanged | the UI is next reworked |
| code names: `edit_map`, `MAP_GUIDE`, `__MAP__`, `map-server`, `selfmap.py`, `python_map.py` | board | yes | the planned `core/`, `interfaces/`, `modules/` move |
| `skills/map` (the business consultation skill) | a business-pack skill | yes | same move |
| `client.yaml`, `~/Clients`, `new_client`, `--clients` | not chosen: a board need not be a client | yes | the owner picks names |
| `.graphboard/` (queue, undo, ledger, windows, archive, session, the old `log.jsonl`) | kept values and line streams in the dataset (S-253) | **no**: not read; `ingest` brings only the board | removed by hand once each board in use is ingested |
| "map" in `bench/`, pack type notes, `docs/diary-2026-12.md` | | left as measured or written | never; pack notes feed calibrated prompts |

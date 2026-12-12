# Deprecations (2026-12-08)

Old names still around after the move to **board**. Use the new word in anything new; remove an old one when its
condition is met. "Map" as a verb ("what would you like to map?") is not deprecated.

| Old | Now | Still works? | Remove when |
|---|---|---|---|
| "map" (a graph instance) | board | wording changed | done |
| `map.yaml` | `board.yaml` | read and written in place | existing folders are renamed; the harness re-pins `graph/map.yaml` first |
| `/c/<name>/map`, `map.json`, the `map` event, `map.html`, `.gitignore` entry | graph / board | yes, unchanged | the UI is next reworked |
| code names: `edit_map`, `MAP_GUIDE`, `__MAP__`, `map-server`, `selfmap.py`, `python_map.py` | board | yes | the planned `core/`, `interfaces/`, `modules/` move |
| `skills/map` (the business consultation skill) | a business-pack skill | yes | same move |
| `client.yaml`, `~/Clients`, `new_client`, `--clients` | not chosen: a board need not be a client | yes | the owner picks names |
| `.graphboard/log.jsonl` (the decision log) | `.graphboard/ledger/` (`ledger.py`) | read, not written: History and `Board.log` show it while a folder has no ledger yet | folders in use have written their first ledger line, and `storage.Files.add_log`/`logged` can go |
| `.mapkit/` state folders (`order-desk-world`, `babyai-world`) | `.graphboard/` | **no**: queue, log and undo are not read | renamed by hand, if wanted |
| "map" in `bench/`, pack type notes, `docs/diary-2026-12.md` | | left as measured or written | never; pack notes feed calibrated prompts |

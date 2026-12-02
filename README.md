# mapkit (working name)

One folder per prospect or client. Their business mapped in adopted terms, every item citing its source, drawn as
a graph you can show them.

    ./mapkit.py serve                   # dashboard over ~/Clients at http://127.0.0.1:8750
    ./mapkit.py serve examples          # the made-up demo
    ./mapkit.py new "Business name"     # or add a prospect in the dashboard
    ./mapkit.py check  ~/Clients/<name> # quotes where they say? references resolve? questions to ask
    ./mapkit.py note   ~/Clients/<name> # keep what was said or pasted (stdin), so the map can cite it
    ./mapkit.py fetch  ~/Clients/<name> URL  # save a public page as text in material/public/, to cite it
    ./mapkit.py edit   ~/Clients/<name> # apply changes (YAML on stdin): all, or none if any adds a problem
    ./mapkit.py render ~/Clients/<name> # the map as one file you can send (it includes the quotes)
    uv run --with pyyaml python -m unittest -q test_mapkit

**Prospecting:** add a prospect with their website, open the chat, and ask it to research them
(`skills/prospect/SKILL.md`). Public sources only; it saves each page it cites, starts the map, and writes
`opening-note.md` for the prospect and `analysis/fit.md` for you. Web research is on only while the stage is
"prospect" and `material/` holds nothing but saved public pages.

**Chat and map:** each client page in the dashboard has "Chat and map": the live map beside a chat with Claude
Code running in that folder (your `claude` login; Haiku by default). The map redraws whenever its file changes,
from the chat or from a terminal, and lights up what changed. The chat agent cannot use the web, and may only run
plain commands; Python can still do anything a script can, so put only material you were given in the folder.

A client folder: `client.yaml` (names its pack), `material/`, `notes/consultation.md`, `analysis/`, `map.yaml`, `report.md`.
To map one, open Claude Code in it (its `CLAUDE.md` points to `skills/map/SKILL.md`) and give it anything, one
piece at a time: it proposes each change with its quote, saves on your yes, and lists questions to ask next. What you put there goes to the model: get the
client's permission first.

**Packs:** the core (`mapkit.py`, `page.html`, `dashboard.py`) knows items, relations, quotes and checks, not what
they mean. A pack under `packs/` says what a map may contain: `pack.yaml` (types, relations), `pack.py` (questions,
headline numbers), `views.js` (the map's views), `consultation.md`, its vocabulary. There is one: `business`.

**Terms** (`packs/business/ontology/`): W3C ORG, FOAF, BPMN 2.0, OCEL, DMN, Valueflows, schema.org, BMM; recovered from
Substrate commit `9484495`, with four additions in `extensions.yaml`. The SSSOM mappings are carried, not used.
**Graph:** AntV G6 5.1.1 (MIT), in `vendor/`.

**What ifs:** `analysis/what-if-*.md`, each written by a script beside it; the dashboard lists them with their
answer. Example: `examples/fernhill/analysis/what_if_labour.py`.

**Not yet:** the skill run from raw material; BPMN import and export; a report page; a real business.
A found quote shows the words are in the file, not that they support the claim.

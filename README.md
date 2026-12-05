# mapkit (working name)

Map anything (systems, organisations, environments, data, ideas) as a typed graph whose items cite their sources:
see it, compute over it, and hand a slice of it to a model. One folder per map. Business mapping is one pack.

    ./mapkit.py serve                   # dashboard over ~/Clients at http://127.0.0.1:8750: "Start a new map"
    ./mapkit.py serve examples          # the made-up business demo
    ./mapkit.py new "Name" --pack general|software|business
    ./mapkit.py check  ~/Clients/<name> # quotes where they say? references resolve? open questions
    ./mapkit.py note   ~/Clients/<name> # keep what was said or pasted (stdin), so the map can cite it
    ./mapkit.py fetch  ~/Clients/<name> URL  # save a public page as text in material/public/, to cite it
    ./mapkit.py edit   ~/Clients/<name> # apply changes (YAML on stdin): all, or none if any adds a problem
    ./mapkit.py find|context|impact|query|export ~/Clients/<name> ...   # search, a slice, what a change reaches, SPARQL
    ./mapkit.py render ~/Clients/<name> # the map as one file you can send (it includes the quotes)
    ./test.sh                           # offline, from the local package cache

**General maps:** "Start a new map" opens a blank graph beside a chat (`skills/graph/SKILL.md`). The ontology starts
nearly empty and grows inside the map (`ontology:` in `map.yaml`). A shared catalog map,
`~/Clients/catalog`, starts from `catalogs/seed` (entries marked `recalled`: model knowledge, not checked).
That chat has no shell or file tools: only the map's MCP server, and web search while web is on. Web is on until
private files are added to `material/`; `web: true|false` in `client.yaml` overrides.

**Slots:** a slot may say `requires: {property: {equals|one_of|has|min|max: value}}` (`"@item.property"` follows
another item); options carry the properties, with `proof: {property: evidence line}`. `./mapkit.py candidates FOLDER
SLOT [--ask]` says fits, fails or unknown. Try `./mapkit.py candidates examples/gears driven-gear`. The ideas behind
this are in `docs/theory.md`.

**Screen:** each map opens as a content view (`cms.html`): items, graph with type filters, slots, parameters,
connections, types, sources with cited lines, review, questions, pack tools, settings, and the chat beside it.

**Parameters:** a `parameter` item (`paramOf` a part) is a knob with `default`, `value`, `min`, `max`, `choices`,
`unit`. A `slot` is filled by alternatives; a parameter is tuned. The self map (`./mapkit.py self ~/Clients`) lists
mapkit's processes and Claude Code's slots and parameters (`selfruntime.yaml`), each citing a line.

**Core:** every map has parts (`partOf`), slots, options, catalogs, ports (`portOf`) and connections (`joins` two
ports). `derive:` values follow from others and `requires:` may state rules between properties (`expr.py`: arithmetic
and comparisons only). `./mapkit.py connections|candidates|rollup FOLDER ...` judges and sums up.

**Modules:** a pack card may list `encoders`, `processors` and `decoders`, scripts in its folder;
`./mapkit.py tools FOLDER` lists them and `run FOLDER TOOL` runs one, with changes going through checks and approval.
Pack code runs with your permissions.

**Experience:** the `experience` pack takes what an agent saw, did and got back. Put harness traces in
`material/traces`, then `./mapkit.py run FOLDER traces`, `learn`, `score`. Rules (what each action changes, and when)
are learned by counting, with no model, and scored on held-back episodes. In the default approval setting, learned
rules wait for you in Review.

**Agent:** `./mapkit.py agent` starts Claude Code with a long-term memory map (`~/Clients/memory`), a map of
mapkit's own code (`~/Clients/self`, rebuilt each start) and a git worktree (`~/Clients/agent-workspace`, branch
`self/workspace`) where it may change itself; a person merges. Your words in that session are saved to memory unless
they start "off the record" or look like they hold a secret. Hooks and rules apply to that launch only.

**Approval:** each map has `approve: review|add|auto` (default add). Through MCP, changes the setting does not allow
wait on the map's Review page, or `./mapkit.py review FOLDER --approve ID|all`; `undo` reverts the last save. Slot,
option and catalog are in every map (`core.yaml`).

**MCP:** `mcp_server.py FOLDER` serves one map and the catalog beside it (overview, search, context, impact, query,
read, note, fetch, edit, catalog_find, catalog_add). New map folders have a `.mcp.json`, so Claude Code opened there
can use it.

**Graph files:** each save writes `graph/nodes.jsonl`, `graph/edges.jsonl` and `graph/graph.ttl`. `map.yaml` is the
original. Traversal is NetworkX, SPARQL is rdflib. `impact` follows only relations that declare `affects:`.

**Software maps:** copy source into `FOLDER/material/code`, then
`packs/software/scripts/python_map.py FOLDER | ./mapkit.py edit FOLDER` (Python imports and quoted file names).

## A blank mind on a local model

Needs Docker with the `maximhq/bifrost` image already present, and a local OpenAI-compatible server (here LM Studio).

    ./mapkit.py instance ~/mind --model lmstudio/k2-horizon-3.7b
    ./mapkit.py gateway ~/mind            # Bifrost, this machine only; --down stops it
    ./mapkit.py instance ~/mind --check   # does the model answer and call tools?
    ./mapkit.py serve ~/mind

Claude Code runs with its own config folder and a placeholder key, so your login is not sent. Anthropic does not
support Claude Code with other models. With a 3.7B model on a GTX 1070, replies took 6 to 50 s; on CPU, minutes.
Each message carries the map and latest turns, the model keeps things with `remember`, and loops are cut off.

## What changes, and what is already there

When a value or link is replaced, the old one stays on the item under `was:` with the day it stopped; the current value
stays plain (`history.py`).

To have a decision model on this computer check each new item against the map, put in the instance's `mapkit.yaml`:

    same: {decider: http://127.0.0.1:8092}

It never merges: it points the model to the existing item, or leaves the new one for you in Review (`same.py`).

## Business maps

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

**Packs:** the core knows items, relations, quotes and checks, not what they mean. A pack under `packs/` is a card,
`pack.yaml`, naming at least its types (a bare list will do); it may add relations, `pack.py` (questions, headline
numbers), `views.js`, and guidance. There are three: `general`, `software`, `business`.

**Terms** (`packs/business/ontology/`): W3C ORG, FOAF, BPMN 2.0, OCEL, DMN, Valueflows, schema.org, BMM; recovered from
Substrate commit `9484495`, with four additions in `extensions.yaml`. The SSSOM mappings are carried, not used.
**Graph:** AntV G6 5.1.1 (MIT), in `vendor/`.

**What ifs:** `analysis/what-if-*.md`, each written by a script beside it; the dashboard lists them with their
answer. Example: `examples/fernhill/analysis/what_if_labour.py`.

**Not yet:** the skill run from raw material; BPMN import and export; a report page; a real business.
A found quote shows the words are in the file, not that they support the claim.

# graphboard

graphboard is two things:

- **The map.** A board is a typed graph of anything: systems, organisations, environments, data or ideas. Every item
  cites the lines it came from. You can see a board, check it, change it under review and undo, compute over it, and
  hand a slice of it to a model. A board lives in its Cognee dataset; its folder keeps the sources it cites and the
  exports. Packs (general, software, business) give its words, each a term from a published ontology.
- **Plugins for Cognee,** the memory engine (Substrate S-246). Cognee stores, extracts and searches. graphboard adds
  what it lacks, in `graphboard_cognee/`:
  - an extractor that keeps only what the text says;
  - a fact check through Cascode;
  - a route that indexes a board without model calls.

  Recall on a board uses words first, then "near in meaning" from Cognee.

graphboard no longer extracts by itself and has no store engine of its own. In Substrate, its skills and tools are
loaded by the manager agent (S-239). The dashboard, chat and `agent` command below remain until Substrate's desktop
and manager replace them.

    ./graphboard.py serve                   # dashboard over ~/Clients at http://127.0.0.1:8750: "Start a new board"
    ./graphboard.py serve examples          # the made-up business demo
    ./graphboard.py new "Name" --pack general|software|business
    ./graphboard.py check  ~/Clients/<name> # quotes where they say? references resolve? open questions
    ./graphboard.py note   ~/Clients/<name> # keep what was said or pasted (stdin), so the board can cite it
    ./graphboard.py fetch  ~/Clients/<name> URL  # save a public page as text in material/public/, to cite it
    ./graphboard.py edit   ~/Clients/<name> # apply changes (YAML on stdin): all, or none if any adds a problem
    ./graphboard.py find|context|impact|query|export ~/Clients/<name> ...   # search, a slice, what a change reaches, SPARQL
    ./graphboard.py render ~/Clients/<name> # the board as one file you can send (it includes the quotes)
    ./graphboard.py review|undo ~/Clients/<name>  # what waits for approval; revert the last save
    ./graphboard.py ledger ~/Clients/<name> --verify  # everything done to the board, who did it; check the chain and replay
    ./test.sh                           # offline, from the local package cache

`./test.sh` needs `uv` and the packages in its cache. The calibration tests import Cascode from `../Dual-Process Harness`
(or `CASCODE=<folder> ./test.sh`); without it they fail with an error saying so.

**General boards:** "Start a new board" opens a blank graph beside a chat (`skills/graph/SKILL.md`). The board's own
words (its `ontology:`) start nearly empty and grow inside the map; each takes a catalog term, or waits for the learner. A shared catalog board,
`~/Clients/catalog`, starts from `catalogs/seed` (entries marked `recalled`: model knowledge, not checked).
That chat has no shell or file tools: only the board's MCP server, and web search while web is on. Web is on until
private files are added to `material/`; `web: true|false` in `client.yaml` overrides.

**Screen:** each board opens as a content view (`cms.html`): items, graph with type filters, types, sources with cited
lines, review, questions, pack tools, settings, and the chat beside it. A board's modules add their own sections.

**Core:** every board has parts (`partOf`) and needs (`needs`); `./graphboard.py rollup FOLDER ITEM` sums up a branch.

**Design module** (`packs/design`): slots, options, catalogs, parameters, ports and connections. A board has it when its
pack (`software` does) or `client.yaml` says `modules: [design]`, or as soon as it uses one of those types, their
relations (`fills`, `listedIn`, `paramOf`, `portOf`, `joins`) or the fields `requires`, `derive`, `proof`. A word the
pack defines itself, such as `fills` in `business`, does not count. Other boards and their agents see none of it.

A slot may say `requires: {property: {equals|one_of|has|min|max: value}}` (`"@item.property"` follows another item);
options carry the properties, with `proof: {property: evidence line}`. `./graphboard.py candidates FOLDER SLOT [--ask]`
says fits, fails or unknown. Try `./graphboard.py candidates examples/gears driven-gear`. A `parameter` item (`paramOf` a
part) is a knob with `default`, `value`, `min`, `max`, `choices`, `unit`: a slot is filled by alternatives, a
parameter is tuned. A `connection` `joins` two ports (`portOf` parts), and `./graphboard.py connections FOLDER` judges
them. `derive:` values follow from others and `requires:` may state rules between properties (`expr.py`: arithmetic
and comparisons only; the judging is `compat.py`). The self board (`./graphboard.py self ~/Clients`) lists graphboard's
processes and Claude Code's slots and parameters (`selfruntime.yaml`), each citing a line. The ideas behind this are
in `docs/theory.md`.

**Pack tools:** a pack card may list `encoders`, `processors` and `decoders`, scripts in its folder;
`./graphboard.py tools FOLDER` lists them and `run FOLDER TOOL` runs one, with changes going through checks and approval.
Pack code runs with your permissions.

**Experience:** the `experience` pack takes what an agent saw, did and got back. Put harness traces in
`material/traces`, then `./graphboard.py run FOLDER traces`, then `learn`, then `score`. Rules (what each action changes, and when)
are learned by counting, with no model, and scored on held-back episodes. In the default approval setting, learned
rules wait for you in Review.

**Agent:** `./graphboard.py agent` starts Claude Code with a long-term memory board (`~/Clients/memory`), a board of
graphboard's own code (`~/Clients/self`, rebuilt each start) and a git worktree (`~/Clients/agent-workspace`, branch
`self/workspace`) where it may change itself; a person merges. Your words in that session are saved to memory unless
they start "off the record" or look like they hold a secret. Hooks and rules apply to that launch only. In Substrate,
a manager agent is to load graphboard's skills and tools instead of running this agent (Substrate S-239; until then
Substrate's `start.sh` runs `graphboard.py agent`).

**Approval:** each board has `approve: review|add|auto` (default add). Through MCP, changes the setting does not allow
wait on the board's Review page, or `./graphboard.py review FOLDER --approve ID|all`; `undo` reverts the last save.

**MCP:** `mcp_server.py FOLDER` serves one board and the catalog beside it (overview, search, recall, context, impact, rollup,
query, answer, read, note, fetch, edit, remember, ledger, pack_tools, run_tool, catalog_find, catalog_add; with the design
module, candidates and connections), over stdio. `--actor NAME` names who its callers are in the board's ledger (default
`agent`); no tool call can name another. `mcp_server.py FOLDER --http HOST:PORT` serves Streamable HTTP at `/mcp`
instead (a bare PORT binds 127.0.0.1; there is no authentication, so put a reverse proxy in front for anything else).

**Ledger:** every operation on a board is a line in its dataset's `main` stream (`ledger.py`): seq, time, op (`observe`,
`decide`), the agent (from how it connected: the person at the command line or screen, `--actor` on the command line or
the MCP server), activity, cause, the changes, a hash of the line and, when the chain is on, the hash of the line before.
One writer at a time per board (a lock in the runtime folder); a change made to the dataset outside graphboard is
recorded as the person's at the next write; a change sent with `based_on` (the seq the writer read) that would replace a field changed since is refused
as stale. `see` lines (the `see` stream) can be compacted (`compact: {see: 90d}`, checked every 1000th); the chain is
on unless `chain: off`. Read it with
`graphboard.py ledger FOLDER [--since N] [--see] [--verify]`, MCP `ledger`, `GET /c/<board>/ledger` on the dashboard, or
the content screen's History. `--verify` checks the chain and that replaying the ledger onto an empty board gives the
board back.

**Window (the `agent` module):** `graphboard.py window FOLDER` (MCP `window`) is what one agent sees now, under a budget
(`window.py`): always its goals, its open tasks and pinned items, then what bears on the message, times salience.
Settings are `window:` in `client.yaml` (or `graphboard.yaml`), and one agent's own under `keeps: {window: {<agent>:
{budget, always, mounts, trusted}}}`. Window state (`turn`, `seen`, `salience`, `evicted`) is per agent, kept
beside the board as `windows/<agent>`, never on it. The pack's processors: `salience` (used items up, items shown and never used
down; no board change, no ledger line) and `retention` (the board's `keeps.retention` rules, only if it declares any:
`evict` from the next window, `archive` to the kept `archive/<id>` with an `archive` ledger line, undone by
`window.restore`; an agent cannot archive a pinned item or a goal or task it has not taken).
A host that shows MCP Apps gets the board as a graph with search (`graph_view`, `ui://graphboard/board`,
`views/board.html`). New board folders have a `.mcp.json`, so Claude Code opened there can use it.

**Claude Code plugin:** `claude --plugin-dir <this folder>` adds the skills, an MCP server `memory` over one memory board,
and hooks (`hooks/hooks.json`): at the start of a session a summary of the board, and each prompt saved as a note it can
cite. The board is `$GRAPHBOARD_ROOT/memory` (default `~/.graphboard/memory`), made on first use with `approve: add`;
`./graphboard.py memory ROOT` makes and prints it. The memory pack has `hypothesis` items (status, confidence, date) and
`tests` links; `skills/concepts` learns concepts with them, and `examples/concepts` holds seed beliefs.

**Outside sources:** `sources: {name: folder}` in `client.yaml` lets a board cite files where they live
(`stated | name:path:L3-L5 | "words"`), with a fingerprint of the lines; when they change the claim is shown as stale.
`./graphboard.py watch FOLDER [--once]` notices changes and encodes them again (`sources.py`).

**Answers:** questions registered in a board's `queries.yaml` are answered by SPARQL instead of a model, in the decision
wire's shape: `./graphboard.py answer FOLDER JSON`, MCP `answer`, or `POST /c/<board>/v1/systemone` on the dashboard
(`answers.py`). `sealed: true` in `client.yaml` keeps evaluation names out of the graph and its requests (`sealing.py`).

**Ontologies:** a board's types and relations are to be terms of published ontologies, not words of its own (S-255,
`docs/ontology-catalogs-2026-12-12.md`). `ontologies.yaml` pins them: gist over BFO 2020 by default (the gistBFO bridge),
with W3C ORG, FOAF, PROV-O, SKOS and schema.org. `graphboard.py ontologies load` puts every class and property in
Cognee's `gb_ontologies` dataset; `graphboard.py ontologies search "a company that supplies us" --kind class --in
gist,org` finds the terms nearest in meaning. Bridges say which terms match, in the Turtle Cognee reads (OWL where
sure, SKOS mapping properties where not): `graphboard.py ontologies mappings org:Organization` lists them. Each pack
names its ontologies and gives every type and relation a catalog `term` (and how near it is, `match`); a board's own
words take one too, or none until the learner adopts one. Nothing is minted.

**The learner** (`learner.py`, step 5): for each of a board's own words with no term, `graphboard.py learn FOLDER` (MCP
`learn`) searches the catalog and asks Cascode's skill `skills/learner/adopt-term`, served by `cascode serve`, which
term it means; the pick waits in Review like any ontology change, and the person's approve or reject goes back to
Cascode as the decision's outcome. `learn match A B` asks `skills/learner/match-terms` how two terms match, for a
bridge. Same-or-new stays with `same.py`. On by `learner: {adopt-term: URL, match-terms: URL}` in `graphboard.yaml`;
measured by `bench/terms.py` on the packs' own words, held back.

**Graph files:** `export` writes `graph/nodes.jsonl`, `graph/edges.jsonl`, `graph/graph.ttl` and `graph/board.yaml`
(outputs; the dataset is the original). Traversal is NetworkX, and `query` is SPARQL with rdflib over the board's
fields and adopted terms. Cognee's own `/api/v1/datasets/{id}/sparql` sees the same items and links under the same
addresses (`urn:graphboard:item:<name>`), without fields. Each save sends the board's words (its pack's types and
relations) as the dataset's graph schema, and text cognified into the dataset is extracted in those words. `impact` follows only relations that declare `affects:`.

**Software boards:** copy source into `FOLDER/material/code`, then
`packs/software/scripts/python_map.py FOLDER | ./graphboard.py edit FOLDER` (Python imports and quoted file names).

## A blank mind on a local model

A folder with a `graphboard.yaml` naming the model and a gateway that speaks Anthropic's Messages API (the fields are at
the top of `local.py`), and one board in it. Substrate's `start.sh` writes both and runs the gateway; then:

    ./graphboard.py serve ~/mind

Claude Code runs with its own config folder and a placeholder key, so your login is not sent. Anthropic does not
support Claude Code with other models. With a 3.7B model on a GTX 1070, replies took 6 to 50 s; on CPU, minutes.
Each message carries the board and latest turns, the model keeps things with `remember`, and loops are cut off.

## What changes, and what is already there

When a value or link is replaced, the old one stays on the item under `was:` with the day it stopped; the current value
stays plain (`history.py`).

A wrong name, a duplicate or a wrong type is put right with `rename`, `merge` and `retype` (and `rename_type`,
`rename_relation` for the board's own words), through `edit` or on the item page (`reshape.py`). Links, questions and
history follow, and the old name stays as an alias. In a merge the kept item's values stay; what the other said
differently goes under `was:` and becomes a question. An agent's reshape waits for you unless the setting is `auto`.

To have a decision model on this computer check each new item against the board, put in the instance's `graphboard.yaml`:

    same: {decider: http://127.0.0.1:8092}

It never merges: it points the model to the existing item, or leaves the new one for you in Review (`same.py`).

For a held item Review offers Approve (it is new, which answers "different"), It is X (its evidence goes to X, which
answers "same"; anything else proposed is dropped and listed) and Reject (no answer). Approve all is not counted.
`./graphboard.py calibrate ~/Clients` shows the answers, what they support and the lines they would set, per question
wording and model; `--apply`, which you run yourself at a terminal, writes `~/Clients/same-lines.yaml`. A side keeps
its shipped line until the answers set one (that takes 73 without an error to claim under 5%). `--records` prints each
question with its answer as one JSON line (the shape is at the top of `calibrate.py`). Fitting lines needs Cascode's
`cascode.calibration.fit` importable (`PYTHONPATH="../Dual-Process Harness"`); nothing else in graphboard does, and without it the
command stops with an error saying so.

**Recall:** which few items bear on a message (`recall.py`): by words, along links and past links, from the cited
lines and those beside them, with the user's and the mind's own item for "I" and "you", and the last turns for "it".
A local mind sends a board of up to 60 items whole, and of a larger one only what recall picks. For another program:

    ./recall.py ~/mind/mind "who had the bike before?"      # JSON; or {message, said, limit} on stdin; or MCP `recall`

Words alone do not find a synonym. Cognee, the memory engine, can: the board is kept in a Cognee dataset, one passage
per item, sent again only when the board changes, and Cognee's vector search takes up to five places. In the instance's
`graphboard.yaml` (`recall: false` turns the module off):

    recall: {cognee: http://127.0.0.1:8096}                 # on this computer only

`bench/recall_score.py [--cognee URL]` scores it on made-up cases (`bench/recall.yaml`).

## Cognee, the memory engine

graphboard's plugins run inside Cognee's process (`graphboard_cognee/`); graphboard itself never imports Cognee and
reaches it over HTTP. From Cognee's environment, in a folder holding Cognee's `.env`:

    PYTHONPATH=/path/to/graphboard python -m graphboard_cognee.server --port 8096 [--extractor nuextract]

Each plugin fills one of Cognee's slots:

| Plugin | Cognee slot | What it does |
|---|---|---|
| `extractor.py` (`--extractor nuextract`) | graph extraction | NuExtract 2.0 on llama.cpp (`NUEXTRACT_URL`) under the quote rule: an entity or both ends of a relation must appear in the chunk |
| `factcheck.py` (`--cascode URL`) | graph extraction, after the extractor | each kept relation goes to Cascode (`cascode serve --skill skills/factcheck`); only a confident `drop_fact` removes it |
| `server.py` | API routes | `POST /graphboard/v1/index` chunks and embeds a dataset without model calls; a board is a graph already |

Substrate sets this up with `scripts/memory.sh` (S-247, S-248). Every plugin is off until it is named.

## Where it is kept

In Cognee, and only there (S-253). Each board is a dataset named for its folder (`gb_<parent>_<folder>`): its items and
links as nodes and edges, and the rest of its state beside them through graphboard's routes (`graphboard_cognee/board.py`):
kept values (the approval queue, undo, window state, the archive, the chat's session) and line streams (the ledger's
`main` and `see`, the chat). `storage.py` is the client; the server is `cognee: URL` in the instance's `graphboard.yaml`
(default `http://127.0.0.1:8096`, this computer only). The folder keeps what the board cites (`client.yaml`, `material/`,
`notes/`) and the exports. A board as a file comes in with `graphboard.py ingest FOLDER FILE` and goes out with
`export` (`graph/board.yaml`); a hand edit of an exported file changes nothing until it is ingested. Pack tools get the
board's YAML on stdin.

## Business boards

**Prospecting:** add a prospect with their website, open the chat, and ask it to research them
(`skills/prospect/SKILL.md`). Public sources only; it saves each page it cites, starts the board, and writes
`opening-note.md` for the prospect and `analysis/fit.md` for you. Web research is on only while the stage is
"prospect" and `material/` holds nothing but saved public pages.

**Chat and board:** each client page in the dashboard has "Chat and board": the live board beside a chat with Claude
Code running in that folder (your `claude` login; Haiku by default). The board redraws whenever it changes,
from the chat or from a terminal, and lights up what changed. The chat agent cannot use the web, and may only run
plain commands; Python can still do anything a script can, so put only material you were given in the folder.

A client folder: `client.yaml` (names its pack), `material/`, `notes/consultation.md`, `analysis/`, `report.md`; the board is in Cognee.
To map one, open Claude Code in it (its `CLAUDE.md` points to `skills/map/SKILL.md`) and give it anything, one
piece at a time: it proposes each change with its quote, saves on your yes, and lists questions to ask next. What you put there goes to the model: get the
client's permission first.

**Packs:** the core knows items, relations, quotes and checks, not what they mean. A pack under `packs/` is a card,
`pack.yaml`, naming at least its types (a bare list will do); it may add relations, `pack.py` (questions, headline
numbers), `views.js`, and guidance. There are three for business, software and anything else (`general`), beside
`memory` and `experience`. A pack whose card says `module:` (`design`) adds to other packs' boards, through the hooks
listed at `graphboard.hooks`.

**Terms:** the catalog's (`ontologies.yaml`); how the business pack's match BPMN 2.0, OCEL, DMN, Valueflows and BMM is
in `packs/business/ontology/mappings.ttl`.
**Graph:** AntV G6 5.1.1 (MIT), in `vendor/`.

**What ifs:** `analysis/what-if-*.md`, each written by a script beside it; the dashboard lists them with their
answer. Example: `examples/fernhill/analysis/what_if_labour.py`.

**Not yet:** the skill run from raw material; BPMN import and export; a report page; a real business.
A found quote shows the words are in the file, not that they support the claim.

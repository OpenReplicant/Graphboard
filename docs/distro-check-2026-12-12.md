# graphboard as a distro of Cognee: what Cognee replaces, what graphboard keeps

2026-12-12. Owner: "do we need so much separation and wrapping and glue, or can we just integrate directly with cognee
where it makes sense? maybe we frame graphboard as a 'distro' of cognee" ... "yes, drop it and start the distro check",
then: "graphboard should probably be nothing more than a collection of plugins and maybe a UI".

A distro here: Cognee 1.6.12 (21d8e0f, pinned in Substrate) with graphboard's code in Cognee's own process, calling
Cognee's Python API, not its HTTP API from a second process. Substrate's rule 1 (interfaces, not implementations) still
holds between Substrate's products: Cascode and Morphogen are reached over HTTP or commands. Inside the distro,
importing Cognee is the point. The HTTP store tried first (the board as one YAML item of a dataset) worked and was
dropped: it kept Cognee as a file store and graphboard's copies of everything else.

Each row was checked against Cognee's code at that commit.

| graphboard part | Cognee has | Verdict |
|---|---|---|
| A board (`board.yaml`, `storage.py`) | A dataset: graph, vectors, node sets, permissions | **Replace.** A board is a dataset; its items and links are Cognee nodes and edges, written as typed `DataPoint`s with `add_data_points` (no extraction), so Cognee's own search, SPARQL and drawing see them. `board.yaml` becomes an export. |
| Pack vocabularies (types, relations) | A per-dataset graph schema and extraction prompt (`PUT /datasets/{id}/schema`), and `graph_model` on cognify | **Replace the slot, keep the packs.** A pack becomes the dataset's schema and prompt. Cognee only stores the schema; nothing in cognify reads it back, so the distro passes it as `graph_model`. |
| `recall.py` (words, links, Cognee for meaning through one passage per item) | Search types (CHUNKS, CHUNKS_LEXICAL, GRAPH_COMPLETION, ...) over the dataset | **Replace** once items are nodes: the passage copy and its sync go. Keep the link walk only if search over nodes misses what it finds (measure). |
| `graph.py` SPARQL (rdflib), `answers.py` | `POST /datasets/{id}/sparql`: read-only, over the whole dataset graph loaded into rdflib | **Replace** the SPARQL half; `answers.py` queries Cognee's. The NetworkX walks (`context`, `impact`) stay small over Cognee's graph. |
| `sources.py`, `material/`, `notes/`, `fetch`, `note` | Documents as Data items, chunked; `edge_evidence` ties an extracted edge to its chunk | **Replace the store, keep the rule.** Material goes in with `add`; the quote rule checks quotes against the item's raw text. Cognee's edge evidence is per chunk, not per quote, so it does not replace the rule. |
| The quote rule, `check` | Nothing like it | **Keep.** It is graphboard's reason to exist; it already runs in Cognee's graph step (`extractor.py`). |
| `ledger.py` (every edit, who did it, hash chain, replay, `undo`) | A hash-chained provenance ledger, but it records data items going in (one row per item version), never node or edge edits; off by default | **Keep.** Turn Cognee's ledger on for material if wanted; graphboard's ledger records edits to the graph. Replay then rebuilds nodes, not `board.yaml`. |
| `approval.py`, review queue, `cms.py` | Proposals (skill improvements only); conflicts (an LLM review finds competing facts; a person picks one) | **Keep** the approval queue. Conflicts fit one case: competing values on one item, next to `history.py`. |
| `same.py`, `calibrate.py` (same or new, with Cascode) | Entities merge only when names match after lower-casing and spaces to underscores | **Keep**, and apply it to extracted entities too (in the graph step, beside `factcheck.py`). |
| `history.py` (`was:` values) | Conflicts with `kind: time_varying` | **Keep** for now; check whether a conflict row can hold what `was:` does. |
| `reshape.py` (rename, merge, retype) | Nothing for a person to do this | **Keep**, rewritten over nodes. |
| `mcp_server.py` (checked edits, find, context, query) | cognee-mcp: remember, recall, forget, improve, status; no graph edits | **Keep the edit tools**; serve them and Cognee's from one MCP server (cognee-mcp has a tool registry). |
| `selfmap.py` (a board of graphboard's code) | A code graph (`remember` with `content_type: code`) | **Check**: if Cognee's code graph holds what the self board does, drop `selfmap.py`. |
| `window.py`, `boardenv.py`, `cascode_board.py` | Nothing like them | **Keep**: an agent's view under a budget, and the board as Cascode's environment. |
| `compat.py`, `expr.py`, `modules.py`, `sealing.py` | Nothing like them | **Keep**. |
| `views.js`, `page.html` (the drawn map) | A graph visualizer and a frontend | **Keep** as the desktop's view (S-236); compare with Cognee's visualizer later. |
| `dashboard.py`, `chat.py`, `agent.py` | (Substrate's desktop and manager) | **Drop** when those land (S-236, S-239); unchanged by the distro. |
| `local.py` (an instance on a local model) | (Substrate's `memory.sh` configures Cognee) | **Drop**. |
| `graphboard_cognee/` (extractor, fact check, server) | | **Becomes the distro's core**: how graphboard starts Cognee with its parts in place. |

## graphboard as plugins and a UI

What is kept is not a program of its own: each part plugs into one of Cognee's places, in Cognee's process.

| Cognee's place | graphboard's plugins there |
|---|---|
| The graph step of cognify (a task wrapping `extract_content_graph`) | the NuExtract extractor under the quote rule, Cascode's fact check, same-or-new |
| Cognee's FastAPI app (routes under `/graphboard/v1`) | edit with checks, approval, the ledger and undo, reshape, the window |
| cognee-mcp's tools | the checked edit, find, context and query tools |
| A dataset's schema and prompt | the packs |
| A page in Substrate's desktop (S-236) | the drawn map (`views.js`, `page.html`) |

`compat.py`, `expr.py`, `history.py`, `reshape.py` and `window.py` are code those plugins call. The command line stays
as a thin client of the routes, for scripts and tests.

## What changes in one PR

1. Items and links become nodes and edges in the board's dataset. Done.
2. `storage.py`'s file store goes; edits, approval, the ledger and undo work on the dataset. Done (S-253): no file is
   written but exports; `graphboard.py ingest` brings a board written as YAML in.
3. Packs become dataset schemas; recall and SPARQL use Cognee's. Done in part (S-254). Each save sends the board's
   words as its dataset's graph schema (`graphboard.words_spec`: each type an entity, and `Link`, whose `relation` is
   one of the board's relations, as the root, since Cognee's model builder wants a capital root and a pack's relation
   names no target type). The NuExtract graph step reads that schema for the dataset it is cognifying, not through
   `graph_model`: the reply is NuExtract's template either way. Item nodes carry graphboard's IRIs (`ontology_uri`,
   `predicate_uri`), so Cognee's `/sparql` names items and links as `graphboard.py query` does. That query stays
   graphboard's own: Cognee's RDF view has a node's name and its edges, not its fields, types or adopted terms.
   Recall already searches the item nodes; whether its word and link walk is still needed is not yet measured.
   `graph/` is written by `export` only.
4. Material and notes go in as Data; the quote rule reads them there.
5. `local.py` goes. `dashboard.py`, `chat.py` and `agent.py` stay until the desktop and manager replace them.

## Open questions

- A node's id. Cognee makes ids from a name (`uuid5` of the lower-cased name); graphboard's ids are slugs a person
  chose. Use the slug as the name, so one item is one node across rename (`reshape.py` changes the title, not the id).
- Where an item's evidence lives: on the node as a field (simplest) or as edges to the chunks it quotes.
- Whether search over typed nodes finds as well as recall does now: rerun the LongMemEval-S check (20 of 20 at rank 1
  today) and the harder bench the owner proposed (a weaker model on the small bench, for a low baseline).

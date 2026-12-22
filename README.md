# Graphboard

The one thing [Cognee](https://github.com/topoteretes/cognee) lacks for [Substrate](https://github.com/OpenReplicant/Substrate):
building its graph with a small local model that only extracts, under the rule that nothing is kept which the text does
not say.

- `graphboard_cognee/extractor.py`: NuExtract 2.0 (llama.cpp) in Cognee's graph step. An entity, and both ends of a
  relation, must appear word for word in the passage; the rest is dropped and counted.
- `graphboard_cognee/server.py`: Cognee's API server with it in place, since Cognee has no plugin loader.

      PYTHONPATH=/path/to/graphboard python -m graphboard_cognee.server --port 8096 --extractor nuextract

`NUEXTRACT_URL` names the model's server. `./test.sh` runs the tests (needs uv, not Cognee). Substrate builds Cognee with
this at the commit its `repos.yaml` pins; everything else about the memory is Cognee's own, set in Substrate's
`deploy/compose.yaml`.

## Before 2026-12-21

Graphboard was a map and memory of its own: boards with cited sources, checks, approvals and undo, packs, a catalog of
ontologies, a learner, an MCP server, and four more plug-ins (a fact check by Cascode, board routes, the ontology catalog,
commands run after graph writes). Nothing running used them. All of it is at the tag `archive/boards-1`, which also reads
the board folders made with it; its useful mapping ideas went to Morphogen's `map` skill. Earlier still: `archive/app-1`
(the full app) and `archive/app-2`.

Apache-2.0 (`LICENSE`).

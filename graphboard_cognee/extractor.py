"""NuExtract 2.0 on llama.cpp as Cognee's graph extractor (an option for the `graph-extractor` slot).
Tried on LongMemEval on 2026-12-12 (Substrate S-247): NuExtract 2.0 2B, MIT, GGUF Q8_0, two slots on one GPU.

`extract(content, response_model)` has the shape of Cognee's `extract_content_graph`: one chunk in, a KnowledgeGraph
(nodes, edges) out. NuExtract fills a JSON template; graphboard's quote rule then keeps only what the chunk says:
an entity's name must appear verbatim in the chunk (case and spacing aside), and so must both ends of an edge (an end
not listed as an entity is added as one when it is quoted). A reply cut at MAX_TOKENS keeps its complete objects.
What is dropped is counted in STATS, so a run reports how much the rule removed.

A board's dataset has the board's words as its graph schema (graphboard sends them: the pack's types as entities, and
a Link entity whose `relation` lists the pack's relations; board.set_schema). Text cognified into that dataset is
extracted in those words: the template's types are the board's, its relation is one of the board's, and a relation
outside them is dropped. A dataset with no such schema gets TYPES and any relation. The schema is read, not passed as
cognify's graph_model: the reply is NuExtract's template either way.

NUEXTRACT_URL (default http://127.0.0.1:8093/v1) names the server; temperature is 0, as NuMind recommends.
"""
import importlib
import json
import os
import re
import sys

import httpx

URL = os.environ.get("NUEXTRACT_URL", "http://127.0.0.1:8093/v1").rstrip("/")
TYPES = ["person", "pet", "place", "organization", "product", "event", "date", "activity", "preference", "other"]
TEMPLATE = {
    "entities": [{"name": "verbatim-string", "type": TYPES}],
    "relations": [{"subject": "verbatim-string", "relation": "string", "object": "verbatim-string"}],
}
STATS = {"chunks": 0, "entities": 0, "dropped_unquoted": 0, "edges": 0, "dropped_edges": 0, "failed": 0, "truncated": 0,
         "added_endpoints": 0, "dropped_relation": 0}
_client = None


MAX_TOKENS = 1200
OBJ = re.compile(r'\{"(?:name|subject)"[^{}]*\}')  # one complete flat entity or relation object


def squash(text):
    return " ".join(str(text).lower().split())


def node_id(name):
    return re.sub(r"\W+", "_", name.strip().lower()).strip("_")[:80]


def words(spec):
    """(types, relations or None) from a graph-model spec with a Link entity; None for any other spec."""
    entities = (spec or {}).get("entities") or []
    link = next((e for e in entities if e.get("name") == "Link"), None)
    field = next((f for f in (link or {}).get("fields") or [] if f.get("name") == "relation"), None)
    if not field or not field.get("enumValues"):
        return None
    types = [e["name"] for e in entities if e is not link]
    return [*types, *([] if "other" in types else ["other"])], list(field["enumValues"])


async def vocabulary():
    """(types, relations or None) for the dataset being cognified."""
    try:
        from cognee.context_global_variables import current_dataset_id
    except ImportError:                     # the tests, without Cognee
        return TYPES, None
    dataset = current_dataset_id.get()
    if dataset is not None:
        from graphboard_cognee import board
        found = words(await board.schema_of(dataset))
        if found:
            return found
    return TYPES, None


def template(types, relations):
    return {"entities": [{"name": "verbatim-string", "type": types}],
            "relations": [{"subject": "verbatim-string", "relation": relations or "string", "object": "verbatim-string"}]}


async def ask(content, shape=TEMPLATE):
    global _client
    _client = _client or httpx.AsyncClient(timeout=300)
    body = {"model": "NuExtract", "temperature": 0, "max_tokens": MAX_TOKENS, "messages": [
        {"role": "user", "content": f"# Template:\n{json.dumps(shape, indent=4)}\n{content}"}]}
    r = await _client.post(f"{URL}/chat/completions", json=body)
    r.raise_for_status()
    choice = r.json()["choices"][0]
    text = choice["message"]["content"]
    if choice.get("finish_reason") != "length":
        return json.loads(text)
    # A 2B model at temperature 0 sometimes repeats one relation until the cap (2 of 12 sessions in the
    # 2026-12-12 check). Keep the complete objects written before the cut, once each.
    STATS["truncated"] += 1
    cut = text.find('"relations"')
    ents = [json.loads(m) for m in OBJ.findall(text[:cut] if cut >= 0 else text)]
    rels = [json.loads(m) for m in OBJ.findall(text[cut:])] if cut >= 0 else []
    once = lambda xs: list({json.dumps(x, sort_keys=True): x for x in xs}.values())
    return {"entities": once(ents), "relations": once(rels)}


async def extract(content, response_model, *args, **kwargs):
    STATS["chunks"] += 1
    try:
        types, relations = await vocabulary()
        got = await ask(content, template(types, relations))
    except (httpx.HTTPError, ValueError, KeyError):
        STATS["failed"] += 1
        return response_model(nodes=[], edges=[])
    said = squash(content)
    nodes = {}
    for e in got.get("entities") or []:
        name = str((e or {}).get("name") or "").strip()
        if not name:
            continue
        if squash(name) not in said:
            STATS["dropped_unquoted"] += 1
            continue
        nid = node_id(name)
        if nid and nid not in nodes:
            nodes[nid] = {"id": nid, "name": name, "type": (e.get("type") or "other"), "description": ""}
    edges = []
    for rel in got.get("relations") or []:
        s, o, name = (str((rel or {}).get(k) or "").strip() for k in ("subject", "object", "relation"))
        # An end NuExtract did not also list as an entity is kept when it is quoted verbatim in the chunk
        # (the quote rule still holds); an end that is not in the chunk drops the edge.
        if relations and name and name not in relations:
            STATS["dropped_relation"] += 1
            continue
        ends_ok = bool(s and o and name)
        for end in (s, o):
            if ends_ok and node_id(end) not in nodes:
                if node_id(end) and squash(end) in said:
                    nodes[node_id(end)] = {"id": node_id(end), "name": end, "type": "other", "description": ""}
                    STATS["added_endpoints"] += 1
                else:
                    ends_ok = False
        if not ends_ok:
            STATS["dropped_edges"] += 1
            continue
        edges.append({"source_node_id": node_id(s), "target_node_id": node_id(o), "relationship_name": name,
                      "description": f"{s} {name} {o}"})
    STATS["edges"] += len(edges)
    STATS["entities"] += len(nodes)
    return response_model(nodes=list(nodes.values()), edges=edges)


def install():
    """Put `extract` where Cognee's graph task looks up `extract_content_graph`."""
    # cognee.tasks.graph re-exports a function named like this module, so `import ... as` yields the function.
    importlib.import_module("cognee.tasks.graph.extract_graph_from_data")
    target = sys.modules["cognee.tasks.graph.extract_graph_from_data"]
    assert hasattr(target, "extract_content_graph"), "cognee moved extract_content_graph"
    target.extract_content_graph = extract

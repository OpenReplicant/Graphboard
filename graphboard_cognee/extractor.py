"""NuExtract 2.0 on llama.cpp as Cognee's graph extractor (an option for the `graph-extractor` slot).
Tried on LongMemEval on 2026-12-12 (Substrate S-247): NuExtract 2.0 2B, MIT, GGUF Q8_0, two slots on one GPU.

`extract(content, response_model)` has the shape of Cognee's `extract_content_graph`: one chunk in, a KnowledgeGraph
(nodes, edges) out. NuExtract fills a JSON template; graphboard's quote rule then keeps only what the chunk says:
an entity's name must appear verbatim in the chunk (case and spacing aside), and so must both ends of an edge (an end
not listed as an entity is added as one when it is quoted). A reply cut at MAX_TOKENS keeps its complete objects.
What is dropped is counted in STATS, so a run reports how much the rule removed.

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
STATS = {"chunks": 0, "entities": 0, "dropped_unquoted": 0, "edges": 0, "dropped_edges": 0, "failed": 0, "truncated": 0, "added_endpoints": 0}
_client = None


MAX_TOKENS = 1200
OBJ = re.compile(r'\{"(?:name|subject)"[^{}]*\}')  # one complete flat entity or relation object


def squash(text):
    return " ".join(str(text).lower().split())


def node_id(name):
    return re.sub(r"\W+", "_", name.strip().lower()).strip("_")[:80]


async def ask(content):
    global _client
    _client = _client or httpx.AsyncClient(timeout=300)
    body = {"model": "NuExtract", "temperature": 0, "max_tokens": MAX_TOKENS, "messages": [
        {"role": "user", "content": f"# Template:\n{json.dumps(TEMPLATE, indent=4)}\n{content}"}]}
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
        got = await ask(content)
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

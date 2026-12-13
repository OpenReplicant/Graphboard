"""Cascode's fact check in Cognee's graph step (off unless CASCODE_URL is set; Substrate S-247 e).

Each edge the extractor keeps is put to Cascode's decision service (`cascode serve --skill skills/factcheck`,
POST /v1/s1/decide) as one fact and the sentences of its chunk that name either end. A confident `drop_fact`
drops the edge; `keep_fact`, a held decision (nothing confident: the person's to look at) or a failed call keeps it,
so the extractor's own rule (the quote rule for NuExtract) is the fallback. The service only decides; it learns from
outcomes a person posts to it, never from this pipeline. Its traces are Cascode's; nothing of them enters memory.

It wraps whatever `extract_content_graph` Cognee's graph task holds (Cognee's own extractor, or extractor.extract
when installed first): Cognee extracts and stores in one task, and the chunk's text is only at hand at this call.

CASCODE_URL (e.g. http://127.0.0.1:8095) names the service; CASCODE_TOKEN, when the service needs one, is sent as
a bearer token. STATS counts what was asked, kept, dropped, held and failed. Same-or-new for entities is not asked
yet: Cognee merges entities by name.
"""
import importlib
import os
import re
import sys

import httpx

URL = os.environ.get("CASCODE_URL", "").rstrip("/")
TOKEN = os.environ.get("CASCODE_TOKEN") or None
LIMIT = 2000
STATS = {"asked": 0, "kept": 0, "dropped": 0, "held": 0, "failed": 0}
SENTENCE = re.compile(r"(?<=[.!?])\s+|\n+")
_client = None


def field(x, k):
    return x.get(k) if isinstance(x, dict) else getattr(x, k, None)


def passage(text, names):
    """The sentences of the chunk that name any of `names` (case aside); the chunk itself when none do."""
    want = [re.compile(rf"(?<!\w){re.escape(n)}(?!\w)", re.I) for n in names if n]   # whole words: "I" is not in "in"
    said = [s.strip() for s in SENTENCE.split(text) if s.strip() and any(w.search(s) for w in want)]
    return (" ".join(said) or text)[:LIMIT]


async def decide(raw):
    global _client
    _client = _client or httpx.AsyncClient(timeout=180)
    headers = {"authorization": f"Bearer {TOKEN}"} if TOKEN else {}
    r = await _client.post(f"{URL}/v1/s1/decide", json={"raw": raw}, headers=headers)
    r.raise_for_status()
    return r.json()


async def check(content, graph):
    """Keep the edges of one chunk's graph that Cascode does not confidently drop."""
    names = {field(n, "id"): field(n, "name") or field(n, "id") for n in field(graph, "nodes") or []}
    kept = []
    for e in field(graph, "edges") or []:
        s, o = names.get(field(e, "source_node_id"), field(e, "source_node_id")), \
            names.get(field(e, "target_node_id"), field(e, "target_node_id"))
        raw = {"passage": passage(content, [s, o]), "subject": s, "relation": field(e, "relationship_name"),
               "object": o}
        STATS["asked"] += 1
        try:
            got = await decide(raw)
        except (httpx.HTTPError, ValueError):
            STATS["failed"] += 1
            kept.append(e)
            continue
        if got.get("status") != "decided":
            STATS["held"] += 1
            kept.append(e)
        elif got.get("action") == "drop_fact":
            STATS["dropped"] += 1
        else:
            STATS["kept"] += 1
            kept.append(e)
    if isinstance(graph, dict):
        graph["edges"] = kept
    else:
        graph.edges = kept
    return graph


def wrap(inner):
    async def extract(content, response_model, *args, **kwargs):
        return await check(content, await inner(content, response_model, *args, **kwargs))
    extract.wrapped = inner
    return extract


def install():
    """Wrap the `extract_content_graph` Cognee's graph task looks up. Call after extractor.install()."""
    importlib.import_module("cognee.tasks.graph.extract_graph_from_data")
    target = sys.modules["cognee.tasks.graph.extract_graph_from_data"]
    assert hasattr(target, "extract_content_graph"), "cognee moved extract_content_graph"
    target.extract_content_graph = wrap(target.extract_content_graph)

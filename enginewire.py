"""The engine over HTTP (S-231, 2026-12-09): `POST /engine/<graph>/v1/<op>` with a JSON body, beside `/v1/systemone`.

For a caller that writes and counts at run time (the harness's cache, ledger and nearest-neighbour tier) and may not
import graphboard. A few named operations, not SQL: the caller cannot run an arbitrary query. Each answers `{"ok": ...}`.

    node       {id, data}                        upsert a node (data merges)
    get        {id}                              -> the node's data, or null
    edge       {source, relation, target, fields?}
    count      {source, relation, target, name, by?}     -> the number now (atomic on Postgres)
    neighbours {id, relation?, back?}            -> edges
    ancestors  {id, relation, limit?}            -> [[id, depth], ...], nearest first
    vector     {id, model, vector}               put a vector under the model that made it
    nearest    {model, vector, k?}               -> [[id, cosine], ...], closest first

The engine is Postgres when GRAPHBOARD_PG names a database; else the reference engine, kept in files under the board
root and rewritten after each write (a reference: one writer, small graphs). The graph is a name, `[A-Za-z0-9_.-]{1,64}`.
"""
import json
import os
import re
import threading
from pathlib import Path

import engine

GRAPH = re.compile(r"[A-Za-z0-9_.-]{1,64}")
WRITES = {"node", "edge", "count", "vector"}
_open = {}
_lock = threading.Lock()


def open_engine(root, graph):
    """The engine for GRAPH, made once per process."""
    if not GRAPH.fullmatch(graph):
        raise ValueError("a graph name is 1 to 64 letters, digits, dots, dashes or underscores")
    with _lock:
        if graph not in _open:
            url = os.environ.get("GRAPHBOARD_PG")
            if url:
                _open[graph] = engine.Postgres(url, graph)
            else:
                found, folder = engine.Files(), Path(root) / ".graphboard-engine" / graph
                if folder.is_dir():
                    found.load(folder)
                _open[graph] = found
        return _open[graph]


def _text(body, *keys):
    for k in keys:
        if not isinstance(body.get(k), str) or not body[k]:
            raise ValueError(f"{k} must be a non-empty string")
    return [body[k] for k in keys]


def _vector(body):
    v = body.get("vector")
    if not isinstance(v, list) or not v or len(v) > 8192 or not all(isinstance(x, (int, float)) and not isinstance(x, bool) for x in v):
        raise ValueError("vector must be a list of 1 to 8192 numbers")
    return v


def handle(db, op, body):
    """Run one operation against DB; returns the JSON-able answer, or raises ValueError for a bad request."""
    if not isinstance(body, dict):
        raise ValueError("the body must be a JSON object")
    if op == "node":
        (i,) = _text(body, "id")
        if not isinstance(body.get("data", {}), dict):
            raise ValueError("data must be an object")
        db.upsert_node(i, body.get("data", {}))
        return None
    if op == "get":
        (i,) = _text(body, "id")
        return db.get_node(i)
    if op == "edge":
        s, r, t = _text(body, "source", "relation", "target")
        if not isinstance(body.get("fields", {}), dict):
            raise ValueError("fields must be an object")
        db.upsert_edge(s, r, t, body.get("fields", {}))
        return None
    if op == "count":
        s, r, t, n = _text(body, "source", "relation", "target", "name")
        by = body.get("by", 1)
        if isinstance(by, bool) or not isinstance(by, (int, float)):
            raise ValueError("by must be a number")
        return db.count(s, r, t, n, by)
    if op == "neighbours":
        (i,) = _text(body, "id")
        return db.neighbours(i, body.get("relation"), bool(body.get("back")))
    if op == "ancestors":
        i, r = _text(body, "id", "relation")
        limit = body.get("limit", 32)
        if isinstance(limit, bool) or not isinstance(limit, int) or not 1 <= limit <= 64:
            raise ValueError("limit must be an integer from 1 to 64")
        return [list(x) for x in db.ancestors(i, r, limit)]
    if op == "vector":
        i, m = _text(body, "id", "model")
        db.put(i, m, _vector(body))
        return None
    if op == "nearest":
        (m,) = _text(body, "model")
        k = body.get("k", 5)
        if isinstance(k, bool) or not isinstance(k, int) or not 1 <= k <= 100:
            raise ValueError("k must be an integer from 1 to 100")
        return [list(x) for x in db.nearest(m, _vector(body), k)]
    raise ValueError(f"no operation {op!r}; known: node, get, edge, count, neighbours, ancestors, vector, nearest")


def serve_op(root, graph, op, raw):
    """What the HTTP route does: open the engine, run the operation, keep the reference engine's files current."""
    try:
        body = json.loads(raw or b"{}")
    except json.JSONDecodeError as error:
        raise ValueError(f"not JSON: {error}") from error
    db = open_engine(root, graph)
    with _lock:
        found = handle(db, op, body)
        if op in WRITES and isinstance(db, engine.Files):
            db.export(Path(root) / ".graphboard-engine" / graph)
    return {"ok": found}

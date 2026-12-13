"""Commands that run after a write to Cognee's graph, for the kinds of change they ask for (off unless a file lists them).

Every graph write in Cognee ends in `add_data_points`: graphboard's board writes, cognify, `ingest_rdf`. install()
wraps it in this process (graphboard's server runs Cognee in its own), so a change is seen whatever graph store is
pinned, with no polling. Not seen: deletes, which go through other functions, and a process that writes to the stores
directly.

The file (--follow-ups FILE, or GRAPHBOARD_FOLLOW_UPS) is a YAML list:

    - run: [command, arg]                      # the change as JSON on its stdin
      when: {types: [BoardItem, person], relations: [needs]}   # any of these; without when, every change
      at_once: 1                               # how many may run at once (default 1)

A change is {"dataset": id or null, "nodes": [{"id", "type", "kind", "name"}], "edges": [{"source", "target",
"relation"}]}: a node's type is its DataPoint class (BoardItem, Entity, DocumentChunk), kind a board item's type.
A command runs once the write has returned, in the background; how it ended is logged and its output is not read.
A command that writes to the graph makes a change of its own: give it a `when` its own writes do not match.
"""
import asyncio
import importlib
import json
import logging
import os
import sys

import yaml

log = logging.getLogger("graphboard.follow_ups")
RULES = []
_running = set()        # the tasks started, kept until they end


def load(path):
    """The rules in PATH, each with its own limit on how many run at once."""
    with open(path) as f:
        rules = yaml.safe_load(f) or []
    if not isinstance(rules, list):
        raise ValueError(f"{path}: a list of follow-ups")
    out = []
    for r in rules:
        run = r.get("run") if isinstance(r, dict) else None
        if not run or not isinstance(run, list):
            raise ValueError(f"{path}: each follow-up needs run: [command, arg...]")
        when = r.get("when") or {}
        out.append({"run": [str(x) for x in run], "types": set(when.get("types") or []),
                    "relations": set(when.get("relations") or []),
                    "limit": asyncio.Semaphore(int(r.get("at_once") or 1))})
    return out


def describe(nodes, edges, dataset=None):
    """A change from what a write stored: DataPoints, and edges as (source, target, relation, properties)."""
    return {"dataset": None if dataset is None else str(dataset),
            "nodes": [{"id": str(n.id), "type": type(n).__name__, "kind": getattr(n, "kind", None),
                       "name": getattr(n, "name", None)} for n in nodes],
            "edges": [{"source": str(e[0]), "target": str(e[1]), "relation": str(e[2])} for e in edges]}


def matches(rule, change):
    if not rule["types"] and not rule["relations"]:
        return True
    return (any(n["type"] in rule["types"] or n["kind"] in rule["types"] for n in change["nodes"])
            or any(e["relation"] in rule["relations"] for e in change["edges"]))


async def run(rule, change):
    async with rule["limit"]:
        try:
            p = await asyncio.create_subprocess_exec(*rule["run"], stdin=asyncio.subprocess.PIPE,
                                                     stdout=asyncio.subprocess.DEVNULL,
                                                     stderr=asyncio.subprocess.PIPE)
            _, err = await p.communicate(json.dumps(change).encode())
        except OSError as e:
            log.warning("follow-up %s did not start: %s", rule["run"][0], e)
            return None
        if p.returncode:
            log.warning("follow-up %s ended %s: %s", rule["run"][0], p.returncode, err.decode(errors="replace")[-400:])
        return p.returncode


def announce(change, rules=None):
    """Start each matching rule's command; returns the tasks."""
    tasks = [asyncio.ensure_future(run(r, change)) for r in (RULES if rules is None else rules) if matches(r, change)]
    for t in tasks:
        _running.add(t)
        t.add_done_callback(_running.discard)
    return tasks


async def stored(data_points, custom_edges):
    """What a successful add_data_points stored, as a change."""
    from cognee.modules.graph.utils import get_graph_from_model
    nodes, edges, seen = [], list(custom_edges or []), ({}, {}, {})
    for dp in data_points:
        n, e = await get_graph_from_model(dp, *seen)
        nodes += n
        edges += e
    try:
        from cognee.context_global_variables import current_dataset_id
        dataset = current_dataset_id.get()
    except (ImportError, LookupError):
        dataset = None
    return describe(nodes, edges, dataset)


def install(path):
    """Read PATH's rules and wrap add_data_points wherever Cognee's modules hold it. Call after Cognee's app is
    imported, so the modules that took it at import are there to be found."""
    global RULES
    RULES = load(path)
    module = importlib.import_module("cognee.tasks.storage.add_data_points")
    inner = getattr(module, "add_data_points", None)
    assert callable(inner), "cognee moved add_data_points"

    async def add_data_points(data_points, custom_edges=None, *args, **kwargs):
        result = await inner(data_points, custom_edges, *args, **kwargs)
        try:
            announce(await stored(data_points, custom_edges))
        except Exception as e:      # a follow-up never fails the write
            log.warning("follow-ups not started: %s", e)
        return result

    wrapped = 0
    for m in list(sys.modules.values()):
        if (getattr(m, "__name__", "") or "").startswith("cognee") and getattr(m, "add_data_points", None) is inner:
            m.add_data_points = add_data_points
            wrapped += 1
    log.info("follow-ups: %d rules, add_data_points wrapped in %d modules", len(RULES), wrapped)
    return wrapped

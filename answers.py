"""Typed questions answered by a query over the map instead of a model, in the decision wire's shape.

A person registers them in the map folder's queries.yaml:

    confirmed: {type: noul,   sparql: "ASK { ?order mk:confirmed true }", params: [order]}
    next:      {type: choice, sparql: "SELECT ?choice ?weight WHERE { ... }"}
    size:      {type: score,  sparql: "SELECT ?score WHERE { ... }"}

params are taken from the request's state and bound as the query's variables: an item's name binds the item, anything
else a literal. What the graph says has probability 1; a choice with ?weight shares it in proportion. A question the
graph cannot answer (not registered, a param missing, no rows, another type) is left out, for the next tier."""

import time
import uuid
from pathlib import Path

import yaml

import graph


def registered(folder):
    try:
        return yaml.safe_load((Path(folder) / "queries.yaml").read_text()) or {}
    except FileNotFoundError:
        return {}
    except yaml.YAMLError as e:
        raise ValueError(f"queries.yaml: {e}")


def one(rdf, spec, asked, state, prefixes, items):
    """The answer to one question, or None."""
    from rdflib import Literal, URIRef
    bound = {}
    for name in spec.get("params") or []:
        if not isinstance(state.get(name), (str, int, float, bool)):
            return None
        value = state[name]
        bound[name] = URIRef(items[value]) if value in items else Literal(value)
    graph.local_only(spec["sparql"])
    result = rdf.query(prefixes + spec["sparql"], initBindings=bound)
    if spec["type"] == "noul":
        if result.type != "ASK":
            raise ValueError("a noul query is an ASK")
        return {"type": "noul", "noul": 1.0 if result.askAnswer else 0.0}
    names = [str(v) for v in result.vars]
    rows = [dict(zip(names, row)) for row in result]
    if spec["type"] == "score":
        if len(rows) != 1 or rows[0].get("score") is None:
            return None
        return {"type": "score", "score": float(rows[0]["score"]), "confidence": 1.0}
    weights = {}
    for row in rows:
        if row.get("choice") is None:
            continue
        name = str(row["choice"]).removeprefix(graph.NS + "item:")
        if asked.get("criteria") and name not in asked["criteria"]:
            continue
        weights[name] = float(row["weight"]) if row.get("weight") is not None else 1.0
    total = sum(weights.values())
    if total <= 0 or any(w < 0 for w in weights.values()):
        return None
    shares = {n: w / total for n, w in weights.items()}
    shares.update({n: 0.0 for n in asked.get("criteria") or {} if n not in shares})
    best = max(shares, key=shares.get)
    return {"type": "choice", "choice": best, "probabilities": shares, "confidence": shares[best]}


def answer(folder, request):
    """A DecisionResponse for REQUEST {state, questions}, holding only the questions the map can answer."""
    started = time.monotonic()
    if not isinstance(request, dict) or not isinstance(request.get("questions"), dict):
        raise ValueError("a request has state and questions")
    known = registered(folder)
    wanted = {n: q for n, q in request["questions"].items()
              if n in known and isinstance(q, dict) and q.get("type") == known[n].get("type")}
    answers = {}
    if wanted:
        rdf = graph.rdf(folder)
        items = {n["id"]: graph.item_iri(n["id"]) for n in graph.load(folder)[1]}
        for name, asked in wanted.items():
            try:
                found = one(rdf, known[name], asked, request.get("state") or {}, graph.prefixes(), items)
            except Exception as e:  # rdflib raises many kinds for a bad query
                raise ValueError(f"queries.yaml {name}: {str(e)[:200]}")
            if found:
                answers[name] = found
    return {"answers": answers, "model": f"graphboard:{Path(folder).resolve().name}",
            "usage": {"input_tokens": 0, "output_tokens": 0}, "request_id": uuid.uuid4().hex,
            "latency_ms": int((time.monotonic() - started) * 1000)}

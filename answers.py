r"""Typed questions answered by a query over the board instead of a model, in the decision wire's shape.

A person registers them in the board folder's queries.yaml:

    confirmed: {type: noul,   sparql: "ASK { ?order mk:confirmed true }", params: [order]}
    next:      {type: choice, sparql: "SELECT ?choice ?weight WHERE { ... }"}
    size:      {type: score,  sparql: "SELECT ?score WHERE { ... }"}

params are taken from the request's state and bound as the query's variables: an item's name binds the item, anything
else a literal.

An ASK that finds nothing says no, even when the fact was never there. known: is an ASK, with the same params, of what
must be in the graph before the question is answered at all; if it fails, the question is left out:

    delivered: {type: noul, params: [order], known: "ASK { ?order mk:status ?s }",
                sparql: "ASK { ?order mk:status \"delivered\" }"}

A request's state may carry facts for that one call, never saved, in the rows `export` writes:

    facts: {nodes: [{id, type, fields}], edges: [{source, relation, target, fields}]}

They are queried together with the board: a node is item:<id> (joining the board's item of that name), mk:type "<type>",
mk:<field> value; an edge is mk:<relation>. The sender answers for their being certain. What the graph says has probability 1; a choice with ?weight shares it in proportion. A question the
graph cannot answer (not registered, a param missing, no rows, another type) is left out, for the next tier."""

import json
import time
import uuid
from pathlib import Path
from urllib.parse import quote

import yaml

import graph
import sealing
import storage


def registered(folder):
    try:
        return yaml.safe_load((Path(folder) / "queries.yaml").read_text()) or {}
    except FileNotFoundError:
        return {}
    except yaml.YAMLError as e:
        raise ValueError(f"queries.yaml: {e}")


HELD = {}       # folder -> (what the board was, its RDF graph, {item: IRI})


def of_map(folder):
    """The board's RDF graph and item names, rebuilt only when the board or its card changes."""
    folder = Path(folder).resolve()
    card = folder / "client.yaml"
    mark = storage.of(folder).read(), card.read_text() if card.is_file() else None
    held = HELD.get(folder)
    if not held or held[0] != mark:
        held = HELD[folder] = mark, graph.rdf(folder), {n["id"]: graph.item_iri(n["id"], folder) for n in graph.load(folder)[1]}
    return held[1], held[2]


def with_facts(rdf, items, facts, folder):
    """Copies of the graph and the names, holding the request's FACTS as well."""
    from rdflib import Graph, Literal, URIRef
    if not isinstance(facts, dict):
        raise ValueError("facts has nodes and edges")
    merged, names = Graph(), dict(items)
    merged += rdf
    key = lambda name: URIRef(graph.NS + quote(str(name), safe="-_."))

    def node(id):
        names[id] = graph.item_iri(id, folder)
        return URIRef(names[id])

    def add(subject, fields):
        for name, value in (fields or {}).items():
            for v in value if isinstance(value, list) else [value]:
                if v is not None:
                    merged.add((subject, key(name), Literal(json.dumps(v, sort_keys=True) if isinstance(v, dict) else v)))

    try:
        for n in facts.get("nodes") or []:
            subject = node(n["id"])
            if n.get("type"):
                merged.add((subject, key("type"), Literal(n["type"])))
            add(subject, n.get("fields"))
        for e in facts.get("edges") or []:
            s, r, t = node(e["source"]), key(e["relation"]), node(e["target"])
            merged.add((s, r, t))
            if e.get("fields"):
                graph.describe_link(merged, e["source"], e["relation"], e["target"], e["fields"], folder)
    except (KeyError, TypeError, AttributeError) as error:
        raise ValueError(f"facts: a node needs id, an edge source, relation and target ({error!r})")
    return merged, names


def one(rdf, spec, asked, state, prefixes, items):
    """The answer to one question, or None."""
    from rdflib import Literal, URIRef
    bound = {}
    for name in spec.get("params") or []:
        if not isinstance(state.get(name), (str, int, float, bool)):
            return None
        value = state[name]
        bound[name] = URIRef(items[value]) if value in items else Literal(value)
    if spec.get("known"):
        graph.local_only(spec["known"])
        held = rdf.query(prefixes + spec["known"], initBindings=bound)
        if held.type != "ASK":
            raise ValueError("known: is an ASK")
        if not held.askAnswer:
            return None
    graph.local_only(spec["sparql"])
    result = rdf.query(prefixes + spec["sparql"], initBindings=bound)
    if spec["type"] == "noul":
        if result.type != "ASK":
            raise ValueError("a noul query is an ASK")
        return {"type": "noul", "noul": 1.0 if result.askAnswer else 0.0}
    names = [str(v) for v in result.vars]
    rows = [dict(zip(names, row)) for row in result]
    named = {iri: name for name, iri in items.items()}     # an item's address back to its name
    if spec["type"] == "score":
        if len(rows) != 1 or rows[0].get("score") is None:
            return None
        return {"type": "score", "score": float(rows[0]["score"]), "confidence": 1.0}
    weights = {}
    for row in rows:
        if row.get("choice") is None:
            continue
        name = named.get(str(row["choice"]), str(row["choice"]))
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
    """A DecisionResponse for REQUEST {state, questions}, holding only the questions the board can answer."""
    started = time.monotonic()
    if not isinstance(request, dict) or not isinstance(request.get("questions"), dict):
        raise ValueError("a request has state and questions")
    sealing.refuse_request(folder, request.get("state") or {})
    known = registered(folder)
    wanted = {n: q for n, q in request["questions"].items()
              if n in known and isinstance(q, dict) and q.get("type") == known[n].get("type")}
    answers = {}
    if wanted:
        state = request.get("state") or {}
        rdf, items = of_map(folder)
        if state.get("facts"):
            rdf, items = with_facts(rdf, items, state["facts"], folder)
        for name, asked in wanted.items():
            try:
                found = one(rdf, known[name], asked, state, graph.prefixes(folder), items)
            except Exception as e:  # rdflib raises many kinds for a bad query
                raise ValueError(f"queries.yaml {name}: {str(e)[:200]}")
            if found:
                answers[name] = found
    return {"answers": answers, "model": f"graphboard:{Path(folder).resolve().name}",
            "usage": {"input_tokens": 0, "output_tokens": 0}, "request_id": uuid.uuid4().hex,
            "latency_ms": int((time.monotonic() - started) * 1000)}

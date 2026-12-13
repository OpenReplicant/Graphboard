"""The board as a graph that engines can use: JSON lines and Turtle on disk, traversal with NetworkX, SPARQL with rdflib.

board.yaml stays the original; everything here is generated from it."""

import json
import re
from pathlib import Path
from urllib.parse import quote

import yaml

import graphboard
import sealing
import storage

NS = "urn:graphboard:"
PREFIXES = {**graphboard.catalogued(), "dcterms": "http://purl.org/dc/terms/", "owl": "http://www.w3.org/2002/07/owl#", "rdf": "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
            "rdfs": "http://www.w3.org/2000/01/rdf-schema#"}      # the catalog's ontologies, and RDF's own
# The board's own words (its type names, relations and fields) are custom:<word>. A field the core gives one meaning
# is written with its standard term instead, and read back from it.
FIELD_TERMS = {"description": "dcterms:description", "source": "dcterms:source", "validFrom": "schema:validFrom",
               "validThrough": "schema:validThrough"}
NUMBER = re.compile(r"^-?(0|[1-9]\d*)(\.\d+)?$")


def typed(value):
    """A number written as one stays a number."""
    if isinstance(value, str) and NUMBER.match(value):
        return float(value) if "." in value else int(value)
    if isinstance(value, list):
        return [typed(v) for v in value]
    return value if isinstance(value, (str, int, float, bool)) else str(value)


def written(folder):
    """{item name: its fields as written}, or {} when the board cannot be read."""
    try:
        doc = yaml.safe_load(storage.of(folder).read() or "") or {}
        return {str(n): f or {} for g in (doc.get("items") or {}).values() for n, f in (g or {}).items()}
    except (OSError, yaml.YAMLError, AttributeError):
        return {}


def load(folder):
    """(checked board, nodes, edges). Node fields keep their types; each edge is one record."""
    folder = Path(folder)
    data = graphboard.build(folder)
    raw = written(folder)
    nodes, edges, known = [], [], {i["id"] for i in data["items"]}
    for i in data["items"]:
        fields = {k: typed((raw.get(i["id"]) or {}).get(k, v)) for k, v in i["fields"].items()}
        nodes.append({"id": i["id"], "type": i["type"], "term": i["term"], "title": i["title"], "fields": fields,
                      "evidence": i["evidence"], **({"was": i["was"]} if i["was"] else {})})
        edges += [{"source": i["id"], "relation": r, "target": t,
                   **({"fields": i["link_fields"][f"{r}:{t}"]} if f"{r}:{t}" in i["link_fields"] else {})}
                  for r, ts in i["rel"].items() for t in ts if t in known]
    return data, nodes, edges


def iri(term):
    """A term as a full address: a known prefix, a web address, or else a name of our own."""
    term = str(term)
    prefix, _, rest = term.partition(":")
    if prefix in PREFIXES:
        return PREFIXES[prefix] + quote(rest, safe="/#-_.")
    if term.startswith(("http://", "https://")):
        return quote(term, safe=":/#?=&-_.%~")
    return NS + "term:" + quote(term, safe=":-_.")


def word(name):
    """The IRI of a board's own word (custom:<name>), or of the standard term the core writes for that field."""
    return iri(FIELD_TERMS[name]) if name in FIELD_TERMS else NS + quote(str(name), safe="-_.")


def unsealed(folder):
    """Refuse to hand out a sealed graph that holds evaluation material."""
    bad = sealing.in_items(Path(folder).resolve(), graphboard.build(folder)["items"])
    if bad:
        raise ValueError("; ".join(bad[:5]))


def rdf(folder):
    """The board as an rdflib graph. Items are item:<name>; custom:type, custom:<field> and custom:<relation> are the
    board's own words, and rdf:type and the relation's term the adopted ones. rdfs:label is the title, and the fields
    in FIELD_TERMS (description, validFrom, ...) and each evidence line (dcterms:source) are written with standard terms.
    What stopped being so (an item's was:) is a statement of its own, as a link's fields are: rdf:subject the item,
    rdf:predicate custom:<property>, rdf:object the value (the item it named, for a link), schema:validThrough the day
    it stopped, prov:generatedAtTime the day the board learned it when that was later, prov:wasDerivedFrom the item it
    was said of before a merge. So a query can ask what held on a day: what holds now, and what was so until after it."""
    from rdflib import RDF, RDFS, Graph, Literal, Namespace, URIRef
    unsealed(folder)
    data, nodes, edges = load(folder)
    g, custom, item = Graph(), Namespace(NS), Namespace(items(folder))
    g.bind("custom", custom)
    g.bind("item", item)
    for prefix, address in PREFIXES.items():
        g.bind(prefix, Namespace(address), replace=True)
    at = lambda name: URIRef(item_iri(name, folder))
    key = lambda name: URIRef(word(name))
    for n in nodes:
        s = at(n["id"])
        if n["term"]:
            g.add((s, RDF.type, URIRef(iri(n["term"]))))
        g.add((s, custom.type, Literal(n["type"])))
        g.add((s, RDFS.label, Literal(n["title"])))
        for k, v in n["fields"].items():
            for one in v if isinstance(v, list) else [v]:
                g.add((s, key(k), Literal(one)))
        for e in n["evidence"]:
            g.add((s, key("source"), Literal(e["source"])))
    for e in edges:
        ends = (at(e["source"]), at(e["target"]))
        g.add((ends[0], key(e["relation"]), ends[1]))
        term = data["relation_terms"].get(e["relation"])
        if term:            # ^term: the term reads from the target to the source
            g.add((ends[1], URIRef(iri(term[1:])), ends[0]) if term.startswith("^") else
                  (ends[0], URIRef(iri(term)), ends[1]))
        if e.get("fields"):
            describe_link(g, e["source"], e["relation"], e["target"], e["fields"], folder)
    known = {n["id"] for n in nodes}
    for name, fields in written(folder).items():
        if name in known:
            describe_was(g, name, fields.get("was"), known, folder)
    return g


def describe_was(g, name, was, known, folder):
    """An item's was: entries in RDF, each a statement (rdf() says how)."""
    from rdflib import RDF, Literal, URIRef
    for n, w in enumerate(was if isinstance(was, list) else []):
        if not isinstance(w, dict) or not {"property", "value", "until"} <= set(w):
            continue
        s = URIRef(board_iri(folder) + "was:" + quote(name, safe="-_.") + f"/{n}")
        g.add((s, RDF.type, RDF.Statement))
        g.add((s, RDF.subject, URIRef(item_iri(name, folder))))
        g.add((s, RDF.predicate, URIRef(word(w["property"]))))
        for v in w["value"] if isinstance(w["value"], list) else [w["value"]]:
            g.add((s, RDF.object, URIRef(item_iri(str(v), folder)) if str(v) in known else Literal(typed(v))))
        g.add((s, URIRef(iri("schema:validThrough")), Literal(str(w["until"]))))
        if w.get("recorded"):
            g.add((s, URIRef(iri("prov:generatedAtTime")), Literal(str(w["recorded"]))))
        if w.get("from"):
            g.add((s, URIRef(iri("prov:wasDerivedFrom")),
                   URIRef(item_iri(str(w["from"]), folder)) if str(w["from"]) in known else Literal(str(w["from"]))))


def changes_from_rdf(text, format="nt", folder=None):
    """Board changes from RDF in the board's own form, what rdf() writes: an item:<name> with custom:type, rdfs:label,
    custom:<field> values (or FIELD_TERMS' terms) and custom:<relation> to other items, and dcterms:source, each an
    evidence line (kind | source | quote).
    An item is this board's (FOLDER's, items()) or urn:graphboard:item:<name>, which a mapping writes, as it cannot know
    the board. Anything else in the graph is left out, other boards' items too. A mapping file run by Morph-KGC can
    write this form from any format."""
    from urllib.parse import unquote
    from rdflib import RDFS, Graph, Literal, URIRef
    ours = (NS + "item:",) + ((items(folder),) if folder else ())
    name = lambda iri: next((unquote(iri[len(a):]) for a in ours if iri.startswith(a)), None)
    found, links, values = {}, {}, {}
    standard = {iri(term): field for field, term in FIELD_TERMS.items()} | {str(RDFS.label): "title"}
    for s, p, o in Graph().parse(data=text, format=format):
        s, p = name(str(s)), str(p)
        if s is None or not (p.startswith(NS) or p in standard):
            continue
        one = found.setdefault(s, {"set": s})
        key = standard.get(p) or unquote(p[len(NS):])
        if key in ("title", "type") and isinstance(o, Literal):
            one[key] = str(o)
        elif key == "source":
            values.setdefault((s, "evidence"), set()).add(str(o))
        elif isinstance(o, URIRef) and name(str(o)) is not None:
            links.setdefault((s, key), set()).add(name(str(o)))
        elif isinstance(o, Literal) and not key.startswith(("item:", "term:")):
            values.setdefault((s, key), set()).add(str(o))
    line = lambda e: [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", e)]    # by file, then line number
    for (s, key), v in values.items():
        found[s][key] = sorted(v, key=line) if key == "evidence" or len(v) > 1 else next(iter(v))
    for (s, key), v in links.items():
        found[s][key] = sorted(v)
    return sorted(found.values(), key=lambda one: one["set"])


def describe_link(g, source, relation, target, fields, folder):
    """A link's fields in RDF. rdflib has no RDF 1.2 triple terms, so the link gets a node of its own."""
    from rdflib import RDF, Literal, URIRef
    link = URIRef(board_iri(folder) + "link:" + "/".join(quote(part, safe="-_.") for part in (source, relation, target)))
    g.add((link, RDF.type, RDF.Statement))
    g.add((link, RDF.subject, URIRef(item_iri(source, folder))))
    g.add((link, RDF.predicate, URIRef(word(relation))))
    g.add((link, RDF.object, URIRef(item_iri(target, folder))))
    for name, value in fields.items():
        value = json.dumps(value, sort_keys=True) if isinstance(value, (dict, list)) else value
        g.add((link, URIRef(word(name)), Literal(value)))


def export(folder):
    """Write FOLDER/graph/: nodes.jsonl, edges.jsonl and, where rdflib is there, graph.ttl."""
    out = Path(folder) / "graph"
    out.mkdir(exist_ok=True)
    try:
        unsealed(folder)
    except ValueError:                      # nothing is handed out, and an earlier export does not stay
        for name in ("nodes.jsonl", "edges.jsonl", "graph.ttl"):
            (out / name).unlink(missing_ok=True)
        return []
    _, nodes, edges = load(folder)
    written = []
    for name, rows in (("nodes.jsonl", nodes), ("edges.jsonl", edges)):
        (out / name).write_text("".join(json.dumps(r, ensure_ascii=False, default=str) + "\n" for r in rows))
        written.append(out / name)
    try:
        (out / "graph.ttl").write_text(rdf(folder).serialize(format="turtle"))
        written.append(out / "graph.ttl")
    except ImportError:
        (out / "graph.ttl").unlink(missing_ok=True)
    return written


def network(folder):
    import networkx
    data, nodes, edges = load(folder)
    g = networkx.MultiDiGraph()
    g.add_nodes_from((n["id"], n) for n in nodes)
    g.add_edges_from((e["source"], e["target"], e) for e in edges)
    return data, g


def need(g, name):
    if name not in g:
        close = [n for n in g if name.lower() in n.lower()][:5]
        raise ValueError(f"no item called {name!r}" + (f"; near: {', '.join(close)}" if close else ""))


def line(item):
    return f"{item['id']} ({item['type']}): {item['title']}"


def context(folder, name, hops=1, limit=60):
    """What a model needs about NAME: the item with its sources, what lies within HOPS links, and open questions."""
    import networkx
    data, g = network(folder)
    need(g, name)
    near = networkx.single_source_shortest_path_length(g.to_undirected(as_view=True), name, cutoff=max(0, hops))
    chosen = sorted(near, key=lambda n: (near[n], n))[:limit]
    me = g.nodes[name]
    out = [line(me)] + [f"  {k}: {v}" for k, v in me["fields"].items()]
    out += [f"  was ({w['property']}, until {w['until']}): {w['value']}" for w in me.get("was") or []]
    out += [f"  source ({e['trust']}, {e['status']}): {e['source']} {e['quote']}" for e in me["evidence"]]
    links = [e for _, _, e in g.edges(data=True) if e["source"] in chosen and e["target"] in chosen]
    if links:
        out += ["links:"] + [f"  {e['source']} {e['relation']} {e['target']}" for e in links]
    if len(chosen) > 1:
        out += ["around it:"] + ["  " + line(g.nodes[n]) for n in chosen if n != name]
    if len(near) > limit:
        out.append(f"({len(near) - limit} more not shown)")
    asked = [q for about, q in data["questions"] if about in chosen]
    if asked:
        out += ["open questions:"] + ["  " + q for q in asked]
    return "\n".join(out)


def impact(folder, name, hops=0):
    """What a change to NAME reaches, following only relations that say they carry change (affects:).
    Returns [(item, distance, path)], where path reads from NAME outward. HOPS 0: no limit."""
    data, g = network(folder)
    need(g, name)
    carries = {}
    for _, _, e in g.edges(data=True):
        way = data["affects"].get(e["relation"])
        if way:
            if way in ("source", "both"):
                carries.setdefault(e["target"], []).append((e["source"], e["relation"]))
            if way in ("target", "both"):
                carries.setdefault(e["source"], []).append((e["target"], e["relation"]))
    seen, edge, out = {name: [name]}, [name], []
    distance = 0
    while edge and (not hops or distance < hops):
        distance += 1
        following = []
        for a in edge:
            for b, relation in sorted(carries.get(a, [])):
                if b not in seen:
                    seen[b] = seen[a] + [f"({relation})", b]
                    following.append(b)
                    out.append((g.nodes[b], distance, " ".join(seen[b])))
        edge = following
    return out, sorted(data["affects"])


def impact_text(folder, name, hops=0):
    found, relations = impact(folder, name, hops)
    if not relations:
        return "no relation in this board says it carries change (affects: source or target), so nothing can be followed"
    head = f"{len(found)} affected if {name} changes, following {', '.join(relations)}:"
    return "\n".join([head] + [f"  {d}: {line(i)}   via {path}" for i, d, path in found])


def rollup(folder, name, depth=1):
    """A branch of the partOf hierarchy, summed up: what it holds, what crosses its edge, what is open in it."""
    data, g = network(folder)
    need(g, name)
    children, parents = {}, {}
    for a, b, e in g.edges(data=True):
        if e["relation"] == "partOf":
            children.setdefault(b, []).append(a)
            parents.setdefault(a, []).append(b)

    def under(top):
        seen, todo = {top}, [top]
        while todo:
            for c in children.get(todo.pop(), []):
                if c not in seen:
                    seen.add(c)
                    todo.append(c)
        return seen

    def summary(top, indent):
        inside = under(top)
        count = {}
        for n in inside - {top}:
            count[g.nodes[n]["type"]] = count.get(g.nodes[n]["type"], 0) + 1
        out_, in_ = {}, {}
        for a, b, e in g.edges(data=True):
            if e["relation"] != "partOf" and (a in inside) != (b in inside):
                (out_ if a in inside else in_).setdefault(e["relation"], set()).add(b if a in inside else a)
        asked = sum(1 for about, _ in data["questions"] if about in inside)
        gaps = sum(1 for about, _ in data["gaps"] if about in inside)
        pad = "  " * indent
        rows = [pad + line(g.nodes[top])]
        rows += [f"{pad}  {k}: {v}" for k, v in g.nodes[top]["fields"].items() if k != "from"]
        if count:
            rows.append(f"{pad}  holds: " + ", ".join(f"{n} {t}" for t, n in sorted(count.items())))
        for label, found in (("points out", out_), ("pointed at", in_)):
            for relation, others in sorted(found.items()):
                rows.append(f"{pad}  {label} by {relation}: " + ", ".join(sorted(others)[:12]) + (" …" if len(others) > 12 else ""))
        if asked or gaps:
            rows.append(f"{pad}  open: {asked} questions, {gaps} gaps")
        return rows

    def walk(top, indent, seen):
        rows = summary(top, indent)
        if indent < depth:
            for c in sorted(children.get(top, [])):
                if c not in seen:
                    rows += walk(c, indent + 1, seen | {c})
        elif children.get(top):
            rows.append("  " * indent + f"  ({len(children[top])} parts not opened)")
        return rows

    above = [p for p in parents.get(name, [])]
    return "\n".join(([f"part of: {', '.join(sorted(above))}"] if above else []) + walk(name, 0, {name}))


def board_iri(folder):
    """The board's own space, urn:graphboard:<its dataset>: so two boards' items stay two when their graphs meet."""
    return NS + quote(storage.dataset(folder), safe="-_.") + ":"


def items(folder):
    return board_iri(folder) + "item:"


def item_iri(name, folder):
    return items(folder) + quote(name, safe="-_.")


def prefixes(folder):
    """SPARQL prefixes; item: is this board's items, so a query names them as item:<name>."""
    return "".join(f"PREFIX {p}: <{a}>\n" for p, a in {**PREFIXES, "custom": NS, "item": items(folder)}.items())


def local_only(sparql):
    """Refuse a query that would read outside the board."""
    import rdflib.plugins.sparql
    rdflib.plugins.sparql.SPARQL_LOAD_GRAPHS = False
    if re.search(r"(?<![\w:?$-])(service|load|from)(?![\w:-])", sparql, re.I):
        raise ValueError("queries read only this board: no SERVICE, LOAD or FROM")


def query(folder, sparql, limit=200):
    """A SELECT or ASK query over the board. Nothing outside the board is read."""
    local_only(sparql)
    try:
        result = rdf(folder).query(prefixes(folder) + sparql)
        if result.type == "ASK":
            return "yes" if result.askAnswer else "no"
        if result.type != "SELECT":
            raise ValueError("only SELECT and ASK")
        short = lambda v: "" if v is None else str(v).removeprefix(items(folder)).removeprefix(NS)
        rows = ["\t".join(short(v) for v in row) for row in result]
    except ValueError:
        raise
    except Exception as e:  # rdflib raises many kinds for a bad query
        raise ValueError(f"the query could not be run: {graphboard.squash(e)[:300]}")
    head = "\t".join(str(v) for v in result.vars)
    more = [f"({len(rows) - limit} more rows)"] if len(rows) > limit else []
    return "\n".join([head, *rows[:limit], *more]) if rows else "no rows"

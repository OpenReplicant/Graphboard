"""The catalog of ontologies: every class and property of the ontologies in ontologies.yaml, in one Cognee dataset, found
by meaning (Substrate S-255, docs/ontology-catalogs-2026-12-12.md). It is a typed search space: a learner or a modeler
asks "what class is this?" or "what relation joins these?" and picks a published term instead of minting one.

Each term is a node whose id and ontology_uri come from its IRI: a CatalogClass or a CatalogProperty, with its label,
its definition, its publisher's notes on its use (skos:scopeNote) and examples (skos:example), its parents
(rdfs:subClassOf, rdfs:subPropertyOf) and, for a property, its domain and range, all as compact names
(gist:Organization). Its text (label, definition and examples) is embedded, one collection per kind. Parents are
also edges, so Cognee's graph and SPARQL see the hierarchy. A bridge (gistBFO) adds parents across ontologies: a gist
class read in BFO's terms. One CatalogOntology node per ontology keeps its title, version, source and licence.

Mappings (step 3) are bridges too: a bridge is Turtle that Cognee reads as it is (gistBFO, the business pack's
mappings.ttl). Its OWL axioms where a match is sure (owl:equivalentClass, owl:equivalentProperty, and rdfs:subClassOf or
rdfs:subPropertyOf, which become parents) are followed by a cognify with ONTOLOGY_REASONING=owl_rl; its SKOS mapping
properties (skos:exactMatch, closeMatch, broadMatch, narrowMatch, relatedMatch) where it is not are kept on each term as
its matches, and two catalogued terms get an edge named by the predicate. The ontologies and bridges go to Cognee's
ontology store (stored), and a cognify that names their keys (ontology_key) grounds what it extracts in them.

    found = terms(text, fmt, namespace, prefix, prefixes)   # [term dict] of one ontology; no Cognee needed
    joined = bridged(text, fmt, prefixes)                   # {curie: [parent curie]} a bridge adds
    await load(sources, user)                               # rebuild the catalog from SOURCES; {terms, changed, gone}
    await search(query, kind, ontologies, top, user)        # [term dict with likeness], nearest first
    await listed(user)                                      # [ontology dict]
    parents, matches = bridged(text, fmt, prefixes)         # what a bridge says of the terms it names
    await mapped(term, user)                                # TERM's matches (a compact name such as org:Organization)

A reload puts again only what changed (each node carries a digest of its contents)."""
import hashlib
import json
import uuid

DATASET = "gb_ontologies"
SPACE = uuid.UUID("2c5c8a3e-6a7d-4f0e-9a51-3f1d8e7b6c40")   # graphboard's namespace for catalog node ids
KINDS = ("class", "property")
KEY = "gb-"     # the prefix of graphboard's keys in Cognee's ontology store: gb-gist, gb-business
WIDE = 1000     # hits read when only some ontologies are wanted: the search cannot filter, so it reads past the rest

RDFS = "http://www.w3.org/2000/01/rdf-schema#"
SKOS = "http://www.w3.org/2004/02/skos/core#"
SCHEMA = "https://schema.org/"
LABELS = (SKOS + "prefLabel", RDFS + "label")
DEFINITIONS = (SKOS + "definition", "http://purl.obolibrary.org/obo/IAO_0000115", RDFS + "comment",
               "http://purl.org/dc/terms/description")
# What the publisher says about using a term (when it applies, when it does not) and examples of it: gist and BFO write
# them for most terms. Shown to whoever picks a term; the examples are embedded too, the notes not (a "not for X"
# embeds near X).
NOTES = (SKOS + "scopeNote", "http://purl.org/vocab/vann/usageNote", "http://purl.obolibrary.org/obo/IAO_0000600")
EXAMPLES = (SKOS + "example", "http://purl.obolibrary.org/obo/IAO_0000112")
PARENTS = {"class": RDFS + "subClassOf", "property": RDFS + "subPropertyOf"}
DOMAINS = (RDFS + "domain", SCHEMA + "domainIncludes")
RANGES = (RDFS + "range", SCHEMA + "rangeIncludes")
OWL = "http://www.w3.org/2002/07/owl#"
MATCHES = {OWL + "equivalentClass": "owl:equivalentClass", OWL + "equivalentProperty": "owl:equivalentProperty",
           **{SKOS + m: "skos:" + m for m in ("exactMatch", "closeMatch", "broadMatch", "narrowMatch", "relatedMatch")}}
TURNED = {"skos:broadMatch": "skos:narrowMatch", "skos:narrowMatch": "skos:broadMatch"}  # read from the other side

_types = None


def types():
    """CatalogClass, CatalogProperty and CatalogOntology, made once Cognee is importable."""
    global _types
    if _types is None:
        from cognee.infrastructure.engine import DataPoint

        class CatalogClass(DataPoint):
            catalog: str
            name: str               # the compact name: gist:Organization
            ontology: str
            label: str
            text: str               # label, definition and examples: what is embedded
            body: str               # the term as JSON
            digest: str
            metadata: dict = {"index_fields": ["text"]}

        class CatalogProperty(CatalogClass):
            metadata: dict = {"index_fields": ["text"]}

        class CatalogOntology(DataPoint):
            catalog: str
            name: str
            body: str
            digest: str
            metadata: dict = {"index_fields": []}

        _types = {"class": CatalogClass, "property": CatalogProperty, "ontology": CatalogOntology}
    return _types


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:32]


def node_id(iri):
    return uuid.uuid5(SPACE, f"catalog\0{iri}")


def curie(iri, prefixes):
    """IRI as prefix:name, by the longest namespace in PREFIXES ({prefix: namespace}); the IRI itself when none fits."""
    best = max((ns for ns in prefixes.values() if iri.startswith(ns) and len(iri) > len(ns)), key=len, default=None)
    if best is None:
        return iri
    return next(p for p, ns in prefixes.items() if ns == best) + ":" + iri[len(best):]


def _graph(text, fmt):
    from rdflib import Graph
    g = Graph()
    g.parse(data=text, format=fmt)
    return g


def _text(g, s, preds):
    """The English (or untagged) literal of the first of PREDS that S has; '' when none."""
    from rdflib import Literal, URIRef
    for p in preds:
        found = [o for o in g.objects(s, URIRef(p)) if isinstance(o, Literal)]
        best = [o for o in found if o.language in (None, "en", "en-US", "en-GB")]
        if best or found:
            return " ".join(str((best or found)[0]).replace("\\n", "\n").split())
    return ""


def _texts(g, s, preds):
    """Every English (or untagged) literal S has for PREDS, in order, whitespace folded; the other languages only when
    a predicate has no English one."""
    from rdflib import Literal, URIRef
    out = []
    for p in preds:
        found = sorted((o for o in g.objects(s, URIRef(p)) if isinstance(o, Literal)), key=str)
        best = [o for o in found if o.language in (None, "en", "en-US", "en-GB")] or found
        out += [" ".join(str(o).replace("\\n", "\n").split()) for o in best]
    return list(dict.fromkeys(t for t in out if t))


def _names(g, s, preds, prefixes):
    from rdflib import URIRef
    return sorted({curie(str(o), prefixes) for p in preds for o in g.objects(s, URIRef(p)) if isinstance(o, URIRef)})


def terms(text, fmt, namespace, prefix, prefixes):
    """The classes and properties an ontology defines in its own NAMESPACE (not those it only mentions), each
    {iri, name, kind, ontology, label, definition, notes, examples, parents, domain, range}; deprecated and superseded terms left out."""
    from rdflib import OWL, RDF, RDFS as R, Literal, URIRef
    g = _graph(text, fmt)
    kinds = {"class": (OWL.Class, R.Class),
             "property": (OWL.ObjectProperty, OWL.DatatypeProperty, RDF.Property)}
    out, seen = [], set()
    for kind, classes in kinds.items():
        subjects = {s for c in classes for s in g.subjects(RDF.type, c)}
        for s in sorted(subjects, key=str):
            iri = str(s)
            if not isinstance(s, URIRef) or not iri.startswith(namespace) or iri in seen:
                continue
            if (s, OWL.deprecated, Literal(True)) in g or any(g.objects(s, URIRef(SCHEMA + "supersededBy"))):
                continue
            if (s, RDF.type, OWL.AnnotationProperty) in g:
                continue
            seen.add(iri)
            local = iri[len(namespace):]
            term = {"iri": iri, "name": curie(iri, prefixes), "kind": kind, "ontology": prefix,
                    "label": _text(g, s, LABELS) or local, "definition": _text(g, s, DEFINITIONS),
                    "notes": _texts(g, s, NOTES), "examples": _texts(g, s, EXAMPLES),
                    "parents": [p for p in _names(g, s, [PARENTS[kind]], prefixes) if ":" in p]}
            if kind == "property":
                term["domain"] = _names(g, s, DOMAINS, prefixes)
                term["range"] = _names(g, s, RANGES, prefixes)
            out.append(term)
    return out


def bridged(text, fmt, prefixes):
    """(parents, matches) a bridge states between named terms: PARENTS {term: [parent]} from rdfs:subClassOf and
    rdfs:subPropertyOf between catalogued terms; MATCHES [(subject, predicate, object)] from its OWL equivalences and
    SKOS mapping properties, each side a compact name (by PREFIXES, else the bridge's own prefixes, else the IRI)."""
    from rdflib import URIRef
    g = _graph(text, fmt)
    names = {**{p: str(ns) for p, ns in g.namespaces() if p}, **prefixes}
    found, matches = {}, []
    for pred in PARENTS.values():
        for s, o in g.subject_objects(URIRef(pred)):
            if isinstance(s, URIRef) and isinstance(o, URIRef):
                a, b = curie(str(s), prefixes), curie(str(o), prefixes)
                if a != str(s) and b != str(o):
                    found.setdefault(a, set()).add(b)
    for pred, short in MATCHES.items():
        for s, o in g.subject_objects(URIRef(pred)):
            if isinstance(s, URIRef) and isinstance(o, URIRef):
                matches.append((curie(str(s), names), short, curie(str(o), names)))
    return {k: sorted(v) for k, v in found.items()}, sorted(matches)


def noted(text, fmt, prefixes):
    """{term: [note]}: the scope and usage notes a bridge gives catalogued terms (its own, for terms whose publishers give
    none), in English or untagged."""
    from rdflib import URIRef
    g = _graph(text, fmt)
    found = {}
    for s in {s for p in NOTES for s in g.subjects(URIRef(p)) if isinstance(s, URIRef)}:
        name = curie(str(s), prefixes)
        if name != str(s):
            found[name] = _texts(g, s, NOTES)
    return found


def built(sources):
    """The catalog's nodes from SOURCES: [{prefix, namespace, title, version, url, license, role, format, text}], role
    'ontology' or 'bridge'. Each term carries its matches, [{predicate, term}], from either side of a bridge's match, and
    the notes its publisher and any bridge give it.
    Returns ({id: (kind, values)}, [(from id, to id, relation, its IRI)])."""
    prefixes = {s["prefix"]: s["namespace"] for s in sources if s.get("role", "ontology") == "ontology"}
    found, about, matches = {}, {}, []
    for s in sources:
        meta = {k: s.get(k) for k in ("prefix", "namespace", "title", "version", "url", "license", "role")}
        about[s["prefix"]] = meta
        if s.get("role", "ontology") == "ontology":
            for t in terms(s["text"], s.get("format", "turtle"), s["namespace"], s["prefix"], prefixes):
                found[t["name"]] = t
    for s in sources:
        if s.get("role") == "bridge":
            parents, said = bridged(s["text"], s.get("format", "turtle"), prefixes)
            matches += said
            for name, notes in noted(s["text"], s.get("format", "turtle"), prefixes).items():
                if name in found:
                    found[name]["notes"] = sorted({*found[name]["notes"], *notes})
            for name, ps in parents.items():
                if name in found:
                    found[name]["parents"] = sorted({*found[name]["parents"], *ps})
    for t in found.values():
        t["matches"] = []
    for a, p, b in sorted(set(matches)):
        if a in found:
            found[a]["matches"].append({"predicate": p, "term": b})
        if b in found:
            found[b]["matches"].append({"predicate": TURNED.get(p, p), "term": a})
    nodes, edges = {}, []
    for prefix, meta in about.items():
        nodes[str(node_id("ontology:" + prefix))] = ("ontology", {"name": prefix, "body": meta})
    for t in found.values():
        nodes[str(node_id(t["iri"]))] = ("term", t)
        for p in t["parents"]:
            if p in found:
                edges.append((str(node_id(t["iri"])), str(node_id(found[p]["iri"])),
                              "subClassOf" if t["kind"] == "class" else "subPropertyOf", PARENTS[t["kind"]]))
    full = {v: k for k, v in MATCHES.items()}
    for a, p, b in sorted(set(matches)):
        if a in found and b in found:
            edges.append((str(node_id(found[a]["iri"])), str(node_id(found[b]["iri"])), p.split(":")[1], full[p]))
    return nodes, edges


def _text_of(t):
    text = f"{t['label']}: {t['definition']}" if t["definition"] else t["label"]
    if t.get("examples"):
        text += " For example: " + " ".join(t["examples"])
    return text[:1000]


def point(node_id_, kind, values):
    """The DataPoint for one built node."""
    made = types()
    if kind == "ontology":
        body = values["body"]
        return made["ontology"](id=uuid.UUID(node_id_), catalog=DATASET, name=values["name"],
                                body=json.dumps(body, ensure_ascii=False), digest=digest(body))
    t = values
    return made[t["kind"]](id=uuid.UUID(node_id_), ontology_uri=t["iri"], catalog=DATASET, name=t["name"],
                           ontology=t["ontology"], label=t["label"], text=_text_of(t),
                           body=json.dumps(t, ensure_ascii=False), digest=digest(t))


def _props(row):
    from .board import props
    return props(row)


async def _stored():
    from cognee.infrastructure.databases.graph import get_graph_engine
    graph = await get_graph_engine()
    ids = await graph.get_node_ids_by_property(["CatalogClass", "CatalogProperty", "CatalogOntology"], "catalog", [DATASET])
    return {str(_props(r)["id"]): _props(r) for r in (await graph.get_nodes(ids) if ids else [])}


async def load(sources, user):
    """Rebuild the catalog from SOURCES (see built), and put the ontologies and bridges in Cognee's ontology store
    (stored). Returns {terms, changed, gone, stored}."""
    from cognee.infrastructure.databases.graph import get_graph_engine
    from cognee.infrastructure.databases.vector import get_vector_engine
    from cognee.tasks.storage import add_data_points
    from .board import _in
    nodes, edges = built(sources)
    wanted = {i: point(i, kind, values) for i, (kind, values) in nodes.items()}

    async def work():
        stored = await _stored()
        changed = [p for i, p in wanted.items() if stored.get(i, {}).get("digest") != p.digest]
        again = {str(p.id) for p in changed}
        old = [i for i in stored if i not in wanted or i in again]
        if old:
            await (await get_graph_engine()).delete_nodes(old)
            for kind in ("CatalogClass", "CatalogProperty"):
                mine = [uuid.UUID(i) for i in old if stored[i].get("type") == kind]
                if mine:
                    await get_vector_engine().delete_data_points(f"{kind}_text", mine)
        put = [(s, t, r, {"relationship_name": r, "predicate_uri": uri}) for s, t, r, uri in edges
               if s in again or t in again]
        if changed:
            await add_data_points(changed, custom_edges=put or None)
        return {"terms": sum(1 for k, _ in nodes.values() if k == "term"), "changed": len(changed),
                "gone": len([i for i in stored if i not in wanted])}
    done = await _in(DATASET, user, True, work)
    files = {KEY + s["prefix"]: (s["text"], s.get("format", "turtle")) for s in sources
             if s.get("role", "ontology") in ("ontology", "bridge")}
    return {**done, "stored": await stored(files, user)}


async def stored(files, user):
    """Put FILES ({key: (text, rdflib format)}) in Cognee's ontology store for USER, each only when its text changed
    (the description carries its digest); keys of ours (KEY...) not in FILES are removed. Returns the keys a cognify
    names (ontology_key) to use them."""
    import io

    from cognee.api.v1.ontologies.ontologies import OntologyService
    from starlette.datastructures import Headers, UploadFile
    service = OntologyService()
    have = await service.list_ontologies(user)
    suffix = {"turtle": ".ttl", "xml": ".rdf", "nt": ".nt", "json-ld": ".jsonld"}
    for key, (text, fmt) in files.items():
        mark = "graphboard " + digest(text)
        if (have.get(key) or {}).get("description") == mark:
            continue
        if key in have:
            await service.delete_ontology(key, user)
        data = text.encode("utf-8")
        await service.upload_ontology(key, UploadFile(io.BytesIO(data), filename=key + suffix.get(fmt, ".ttl"),
                                                      headers=Headers({"content-type": "application/octet-stream"})),
                                      user, description=mark)
    for key in have:
        if key.startswith(KEY) and key not in files:
            await service.delete_ontology(key, user)
    return sorted(files)


async def search(query, kind, only, top, user):
    """[term with likeness 0..1]: the catalog's terms nearest in meaning to QUERY, of KIND ('class', 'property' or
    None for both), from the ontologies in ONLY (prefixes; all when empty), nearest first."""
    from cognee.infrastructure.databases.graph import get_graph_engine
    from cognee.infrastructure.databases.vector import get_vector_engine
    from .board import _in
    kinds = [kind] if kind else list(KINDS)
    want = set(only or [])

    async def work():
        engine, hits = get_vector_engine(), []
        for k in kinds:
            collection = "CatalogClass_text" if k == "class" else "CatalogProperty_text"
            if await engine.has_collection(collection):
                hits += await engine.search(collection, query, None, WIDE if want else top)
        rows = await (await get_graph_engine()).get_nodes([str(h.id) for h in hits]) if hits else []
        return hits, {str(_props(r)["id"]): _props(r) for r in rows}
    got = await _in(DATASET, user, False, work)
    if got is None:
        return []
    hits, rows = got
    out = []
    for h in sorted(hits, key=lambda h: float(h.score)):
        row = rows.get(str(h.id))
        if row and (not want or row.get("ontology") in want):
            out.append({**json.loads(row["body"]), "likeness": round(max(0.0, 1 - float(h.score)), 3)})
    return out[:top]


async def mapped(term, user):
    """[{predicate, term}]: what the bridges match TERM (a compact name such as org:Organization) to; [] when TERM is
    not in the catalog."""
    from cognee.infrastructure.databases.graph import get_graph_engine
    from .board import _in

    async def work():
        graph = await get_graph_engine()
        ids = await graph.get_node_ids_by_property(["CatalogClass", "CatalogProperty"], "name", [term])
        rows = [_props(r) for r in (await graph.get_nodes(list(ids)) if ids else [])]
        return [m for r in rows if r.get("catalog") == DATASET for m in json.loads(r["body"]).get("matches") or []]
    return await _in(DATASET, user, False, work) or []


async def listed(user):
    from .board import _in

    async def work():
        return [json.loads(n["body"]) for n in (await _stored()).values() if n.get("type") == "CatalogOntology"]
    return await _in(DATASET, user, False, work) or []


def routes(router, get_authenticated_user):
    """POST /ontologies           {sources: [...]}: rebuild the catalog (built's SOURCES); {terms, changed, gone}
    POST /ontologies/search    {query, kind?, ontologies?, top?}: [term with likeness]
    GET /ontologies            [ontology]
    POST /ontologies/mappings  {term}: [{predicate, term}] the term is matched to"""
    from typing import Optional

    from fastapi import Depends
    from pydantic import BaseModel

    class Sources(BaseModel):
        sources: list[dict]

    class Query(BaseModel):
        query: str
        kind: Optional[str] = None
        ontologies: list[str] = []
        top: int = 10

    class Term(BaseModel):
        term: str

    @router.post("/ontologies")
    async def load_catalog(body: Sources, user=Depends(get_authenticated_user)):
        return await load(body.sources, user)

    @router.post("/ontologies/search")
    async def search_catalog(body: Query, user=Depends(get_authenticated_user)):
        return await search(body.query, body.kind, body.ontologies, body.top, user)

    @router.post("/ontologies/mappings")
    async def term_mappings(body: Term, user=Depends(get_authenticated_user)):
        return await mapped(body.term, user)

    @router.get("/ontologies")
    async def list_ontologies(user=Depends(get_authenticated_user)):
        return await listed(user)

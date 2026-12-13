"""The catalog of ontologies: every class and property of the ontologies in ontologies.yaml, in one Cognee dataset, found
by meaning (Substrate S-255, docs/ontology-catalogs-2026-12-12.md). It is a typed search space: a learner or a modeler
asks "what class is this?" or "what relation joins these?" and picks a published term instead of minting one.

Each term is a node whose id and ontology_uri come from its IRI: a CatalogClass or a CatalogProperty, with its label,
its definition, its parents (rdfs:subClassOf, rdfs:subPropertyOf) and, for a property, its domain and range, all as
compact names (gist:Organization). Its text (label and definition) is embedded, one collection per kind. Parents are
also edges, so Cognee's graph and SPARQL see the hierarchy. A bridge (gistBFO) adds parents across ontologies: a gist
class read in BFO's terms. One CatalogOntology node per ontology keeps its title, version, source and licence.

Mappings (step 3) are SSSOM's: each row of a mapping set (subject, predicate, object, justification, confidence) is
one sssom:Mapping, stored as a CatalogMapping node joined to the terms it names by sssom:subject_id and
sssom:object_id; two catalogued terms also get a direct skos edge. What a mapping lets Cognee infer goes to Cognee's ontology store with the ontologies: an exact match at LEAST confidence or more
becomes owl:equivalentClass or owl:equivalentProperty, a broad or narrow match rdfs:subClassOf or rdfs:subPropertyOf;
close and related matches stay mappings only. A cognify that names the keys (ontology_key, see stored) grounds what it
extracts in them, and with ONTOLOGY_REASONING=owl_rl follows the equivalences.

    found = terms(text, fmt, namespace, prefix, prefixes)   # [term dict] of one ontology; no Cognee needed
    joined = bridged(text, fmt, prefixes)                   # {curie: [parent curie]} a bridge adds
    await load(sources, user)                               # rebuild the catalog from SOURCES; {terms, changed, gone}
    await search(query, kind, ontologies, top, user)        # [term dict with likeness], nearest first
    await listed(user)                                      # [ontology dict]
    meta, rows = sssom(text)                                # an SSSOM TSV, its IRIs expanded
    axioms = equivalences(mappings, least)                  # Turtle: what the mappings let a reasoner infer
    await mapped(term, user)                                # [mapping] that names TERM (a compact name or an IRI)

A reload puts again only what changed (each node carries a digest of its contents)."""
import csv
import hashlib
import json
import uuid

DATASET = "gb_ontologies"
SPACE = uuid.UUID("2c5c8a3e-6a7d-4f0e-9a51-3f1d8e7b6c40")   # graphboard's namespace for catalog node ids
KINDS = ("class", "property")
LEAST = 0.9     # an exact, broad or narrow match below this confidence stays a mapping only
KEY = "gb-"     # the prefix of graphboard's keys in Cognee's ontology store: gb-gist, gb-mappings
WIDE = 1000     # hits read when only some ontologies are wanted: the search cannot filter, so it reads past the rest

RDFS = "http://www.w3.org/2000/01/rdf-schema#"
SKOS = "http://www.w3.org/2004/02/skos/core#"
SCHEMA = "https://schema.org/"
LABELS = (SKOS + "prefLabel", RDFS + "label")
DEFINITIONS = (SKOS + "definition", "http://purl.obolibrary.org/obo/IAO_0000115", RDFS + "comment",
               "http://purl.org/dc/terms/description")
PARENTS = {"class": RDFS + "subClassOf", "property": RDFS + "subPropertyOf"}
DOMAINS = (RDFS + "domain", SCHEMA + "domainIncludes")
RANGES = (RDFS + "range", SCHEMA + "rangeIncludes")
OWL = "http://www.w3.org/2002/07/owl#"
SSSOM = "https://w3id.org/sssom/"
STANDARD = {"skos": SKOS, "owl": OWL, "rdfs": RDFS, "semapv": "https://w3id.org/semapv/vocab/", "sssom": SSSOM}
TYPES = {"owl class": "class", "owl object property": "property", "owl data property": "property",
         "rdf property": "property", "skos concept": "class"}    # SSSOM's subject_type and object_type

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
            text: str               # label and definition: what is embedded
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

        class CatalogMapping(DataPoint):
            catalog: str
            name: str               # "org:Organization skos:exactMatch schema:Organization"
            subject: str
            predicate: str
            object: str
            body: str               # the mapping as JSON
            digest: str
            metadata: dict = {"index_fields": []}

        _types = {"class": CatalogClass, "property": CatalogProperty, "ontology": CatalogOntology,
                  "mapping": CatalogMapping}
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


def _names(g, s, preds, prefixes):
    from rdflib import URIRef
    return sorted({curie(str(o), prefixes) for p in preds for o in g.objects(s, URIRef(p)) if isinstance(o, URIRef)})


def terms(text, fmt, namespace, prefix, prefixes):
    """The classes and properties an ontology defines in its own NAMESPACE (not those it only mentions), each
    {iri, name, kind, ontology, label, definition, parents, domain, range}; deprecated and superseded terms left out."""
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
                    "parents": [p for p in _names(g, s, [PARENTS[kind]], prefixes) if ":" in p]}
            if kind == "property":
                term["domain"] = _names(g, s, DOMAINS, prefixes)
                term["range"] = _names(g, s, RANGES, prefixes)
            out.append(term)
    return out


def bridged(text, fmt, prefixes):
    """{term: [parent]}: the subClassOf and subPropertyOf a bridge states between named terms of the catalog."""
    from rdflib import URIRef
    g = _graph(text, fmt)
    found = {}
    for pred in PARENTS.values():
        for s, o in g.subject_objects(URIRef(pred)):
            if isinstance(s, URIRef) and isinstance(o, URIRef):
                a, b = curie(str(s), prefixes), curie(str(o), prefixes)
                if a != str(s) and b != str(o):
                    found.setdefault(a, set()).add(b)
    return {k: sorted(v) for k, v in found.items()}


def sssom(text):
    """(meta, rows) of an SSSOM TSV: META its YAML header (the '#' lines), each row its columns with subject_id,
    predicate_id, object_id and mapping_justification expanded to IRIs by the header's curie_map; confidence a float or
    None."""
    import yaml
    lines = text.splitlines()
    meta = yaml.safe_load("\n".join(line[1:] for line in lines if line.startswith("#"))) or {}
    names = {**STANDARD, **(meta.get("curie_map") or {})}

    def iri(value):
        head, _, rest = (value or "").partition(":")
        return names[head] + rest if rest and head in names else value or ""
    rows = []
    for r in csv.DictReader([line for line in lines if line and not line.startswith("#")], delimiter="\t"):
        r = {k: (v or "").strip() for k, v in r.items() if k}
        for k in ("subject_id", "predicate_id", "object_id", "mapping_justification"):
            r[k] = iri(r.get(k))
        r["confidence"] = float(r["confidence"]) if r.get("confidence") else None
        rows.append(r)
    return meta, rows


def mappings(text, source, prefixes, found):
    """The mappings of one mapping set: [{name, subject, predicate, object (compact names), subject_iri, object_iri,
    predicate_iri, kind, set, source, justification, confidence, comment}]. FOUND is the catalog {iri: term}; KIND is
    'class' or 'property' from the row's types or the catalogued side, else ''."""
    meta, rows = sssom(text)
    names = dict(prefixes)
    for p, ns in {**STANDARD, **(meta.get("curie_map") or {})}.items():
        if p not in names and ns not in names.values():
            names[p] = ns
    out = []
    for r in rows:
        s, p, o = r["subject_id"], r["predicate_id"], r["object_id"]
        kind = (TYPES.get(r.get("subject_type", "").lower()) or TYPES.get(r.get("object_type", "").lower())
                or (found.get(s) or found.get(o) or {}).get("kind", ""))
        c = {"type": SSSOM + "Mapping", "subject": curie(s, names), "predicate": curie(p, names), "object": curie(o, names),
             "subject_iri": s, "predicate_iri": p, "object_iri": o, "kind": kind,
             "set": str(meta.get("mapping_set_id") or source), "source": source,
             "justification": curie(r.get("mapping_justification", ""), names),
             "confidence": r["confidence"], "comment": r.get("comment", "")}
        c["name"] = f"{c['subject']} {c['predicate']} {c['object']}"
        out.append(c)
    return out


def equivalences(found, least=LEAST):
    """Turtle of what the mappings in FOUND let a reasoner infer: exact matches as owl:equivalentClass or
    owl:equivalentProperty, broad and narrow matches as rdfs:subClassOf or rdfs:subPropertyOf (the broader term the
    parent), each only when its kind is known and its confidence is LEAST or more (or not given). Close and related
    matches, and anything else, are left as mappings."""
    from rdflib import Graph, URIRef
    g = Graph()
    g.bind("owl", OWL)
    for c in found:
        if c["kind"] not in KINDS or (c["confidence"] is not None and c["confidence"] < least):
            continue
        s, o = URIRef(c["subject_iri"]), URIRef(c["object_iri"])
        same = URIRef(OWL + ("equivalentClass" if c["kind"] == "class" else "equivalentProperty"))
        under = URIRef(PARENTS[c["kind"]])
        if c["predicate_iri"] == SKOS + "exactMatch":
            g.add((s, same, o))
        elif c["predicate_iri"] == SKOS + "broadMatch":
            g.add((s, under, o))
        elif c["predicate_iri"] == SKOS + "narrowMatch":
            g.add((o, under, s))
    return g.serialize(format="turtle")


def built(sources):
    """The catalog's nodes from SOURCES: [{prefix, namespace, title, version, url, license, role, format, text}], role
    'ontology', 'bridge' or 'mappings' (SSSOM). Returns ({id: (kind, values)}, [(from id, to id, relation, its IRI)])."""
    prefixes = {s["prefix"]: s["namespace"] for s in sources if s.get("role", "ontology") == "ontology"}
    found, about = {}, {}
    for s in sources:
        meta = {k: s.get(k) for k in ("prefix", "namespace", "title", "version", "url", "license", "role")}
        about[s["prefix"]] = meta
        if s.get("role", "ontology") == "ontology":
            for t in terms(s["text"], s.get("format", "turtle"), s["namespace"], s["prefix"], prefixes):
                found[t["name"]] = t
    rows = []
    by_iri = {t["iri"]: t for t in found.values()}
    for s in sources:
        if s.get("role") == "mappings":
            rows += mappings(s["text"], s["prefix"], prefixes, by_iri)
        if s.get("role") == "bridge":
            for name, parents in bridged(s["text"], s.get("format", "turtle"), prefixes).items():
                if name in found:
                    found[name]["parents"] = sorted({*found[name]["parents"], *parents})
    nodes, edges = {}, []
    for prefix, meta in about.items():
        nodes[str(node_id("ontology:" + prefix))] = ("ontology", {"name": prefix, "body": meta})
    for t in found.values():
        nodes[str(node_id(t["iri"]))] = ("term", t)
        for p in t["parents"]:
            if p in found:
                edges.append((str(node_id(t["iri"])), str(node_id(found[p]["iri"])),
                              "subClassOf" if t["kind"] == "class" else "subPropertyOf", PARENTS[t["kind"]]))
    for c in rows:
        here = str(node_id("mapping\0" + "\0".join((c["set"], c["subject_iri"], c["predicate_iri"], c["object_iri"]))))
        nodes[here] = ("mapping", c)
        for side in ("subject", "object"):
            if c[side + "_iri"] in by_iri:
                edges.append((here, str(node_id(c[side + "_iri"])), side + "_id", SSSOM + side + "_id"))
        if c["subject_iri"] in by_iri and c["object_iri"] in by_iri:
            edges.append((str(node_id(c["subject_iri"])), str(node_id(c["object_iri"])),
                          c["predicate_iri"].rsplit("#", 1)[-1].rsplit("/", 1)[-1], c["predicate_iri"]))
    return nodes, edges


def _text_of(t):
    return f"{t['label']}: {t['definition']}"[:1000] if t["definition"] else t["label"]


def point(node_id_, kind, values):
    """The DataPoint for one built node."""
    made = types()
    if kind == "mapping":
        c = values
        return made["mapping"](id=uuid.UUID(node_id_), catalog=DATASET, name=c["name"], subject=c["subject"],
                               predicate=c["predicate"], object=c["object"],
                               body=json.dumps(c, ensure_ascii=False), digest=digest(c))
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
    ids = await graph.get_node_ids_by_property(["CatalogClass", "CatalogProperty", "CatalogOntology", "CatalogMapping"], "catalog", [DATASET])
    return {str(_props(r)["id"]): _props(r) for r in (await graph.get_nodes(ids) if ids else [])}


async def load(sources, user):
    """Rebuild the catalog from SOURCES (see built), and put the ontologies, bridges and the mappings' axioms in
    Cognee's ontology store (stored). Returns {terms, mappings, changed, gone, stored}."""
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
        return {"terms": sum(1 for k, _ in nodes.values() if k == "term"),
                "mappings": sum(1 for k, _ in nodes.values() if k == "mapping"), "changed": len(changed),
                "gone": len([i for i in stored if i not in wanted])}
    done = await _in(DATASET, user, True, work)
    found = [v for k, v in nodes.values() if k == "mapping"]
    files = {KEY + s["prefix"]: (s["text"], s.get("format", "turtle")) for s in sources
             if s.get("role", "ontology") in ("ontology", "bridge")}
    files[KEY + "mappings"] = (equivalences(found), "turtle")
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
    """[mapping]: the mappings whose subject or object is TERM (a compact name such as org:Organization, or an
    IRI), most confident first."""
    from cognee.infrastructure.databases.graph import get_graph_engine
    from .board import _in

    async def work():
        graph = await get_graph_engine()
        ids = set()
        for side in ("subject", "object"):
            ids |= set(await graph.get_node_ids_by_property(["CatalogMapping"], side, [term]))
        rows = [_props(r) for r in (await graph.get_nodes(list(ids)) if ids else [])]
        if not rows and "://" in term:
            rows = [n for n in (await _stored()).values() if n.get("type") == "CatalogMapping"
                    and term in (json.loads(n["body"])["subject_iri"], json.loads(n["body"])["object_iri"])]
        return [json.loads(r["body"]) for r in rows]
    found = await _in(DATASET, user, False, work) or []
    return sorted(found, key=lambda c: (-(c["confidence"] if c["confidence"] is not None else 1), c["name"]))


async def listed(user):
    from .board import _in

    async def work():
        return [json.loads(n["body"]) for n in (await _stored()).values() if n.get("type") == "CatalogOntology"]
    return await _in(DATASET, user, False, work) or []


def routes(router, get_authenticated_user):
    """POST /ontologies           {sources: [...]}: rebuild the catalog (built's SOURCES); {terms, changed, gone}
    POST /ontologies/search    {query, kind?, ontologies?, top?}: [term with likeness]
    GET /ontologies            [ontology]
    POST /ontologies/mappings  {term}: [mapping] naming the term"""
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

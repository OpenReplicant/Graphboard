"""graphboard's plugins for Cognee, without Cognee: the extractor against a stand-in NuExtract server, the fact check
against a stand-in Cascode service."""
import asyncio
import http.server
import json
import threading
import logging
import unittest

from graphboard_cognee import extractor, factcheck

logging.getLogger("httpx").setLevel(logging.WARNING)


class Graph:
    """Stands in for Cognee's KnowledgeGraph."""
    def __init__(self, nodes, edges):
        self.nodes, self.edges = nodes, edges


class Stub(http.server.BaseHTTPRequestHandler):
    reply, asked = {}, []

    def log_message(self, *a): pass

    def do_POST(self):
        Stub.asked.append(json.loads(self.rfile.read(int(self.headers["content-length"]))))
        body = json.dumps({"choices": [Stub.reply]}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.end_headers()
        self.wfile.write(body)


class ExtractorTest(unittest.TestCase):
    def setUp(self):
        httpd = http.server.HTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        old = extractor.URL
        extractor.URL, extractor._client = f"http://127.0.0.1:{httpd.server_address[1]}/v1", None
        self.addCleanup(setattr, extractor, "URL", old)
        for k in extractor.STATS:
            extractor.STATS[k] = 0

    def run_on(self, text, content, finish="stop"):
        Stub.reply = {"message": {"content": content}, "finish_reason": finish}
        extractor._client = None                  # a client is bound to the loop that made it
        return asyncio.run(extractor.extract(text, Graph))

    def test_only_what_the_chunk_says_is_kept(self):
        text = "user: I took Lola to Petco on Saturday."
        got = self.run_on(text, json.dumps({
            "entities": [{"name": "Lola", "type": "pet"}, {"name": "a unicorn", "type": "other"}],
            "relations": [{"subject": "Lola", "relation": "visited", "object": "Petco"},
                          {"subject": "Lola", "relation": "lives in", "object": "Atlantis"}]}))
        self.assertEqual(sorted(n["id"] for n in got.nodes), ["lola", "petco"])
        self.assertEqual([(e["source_node_id"], e["target_node_id"]) for e in got.edges], [("lola", "petco")])
        self.assertEqual({k: extractor.STATS[k] for k in ("dropped_unquoted", "added_endpoints", "dropped_edges")},
                         {"dropped_unquoted": 1, "added_endpoints": 1, "dropped_edges": 1})

    def test_a_reply_cut_at_the_cap_keeps_its_complete_objects_once(self):
        text = "user: I bought Bitcoin from Coinbase."
        loop = '{"subject": "I", "relation": "bought", "object": "Bitcoin"}, ' * 30
        cut = '{"entities": [{"name": "Bitcoin", "type": "product"}, {"name": "Coinbase", "type": "organization"}], ' \
              '"relations": [{"subject": "Bitcoin", "relation": "bought from", "object": "Coinbase"}, ' + loop + '{"subj'
        got = self.run_on(text, cut, finish="length")
        self.assertEqual(sorted(n["id"] for n in got.nodes), ["bitcoin", "coinbase", "i"])
        self.assertEqual(len(got.edges), 2)
        self.assertEqual(extractor.STATS["truncated"], 1)

    def test_a_board_dataset_is_extracted_in_its_words(self):
        spec = {"entities": [{"name": "person"}, {"name": "unit"},
                             {"name": "Link", "fields": [{"kind": "enum", "name": "relation", "enumValues": ["memberOf"]},
                                                         {"name": "subject"}, {"name": "object"}]}]}
        self.assertEqual(extractor.words(spec), (["person", "unit", "other"], ["memberOf"]))
        self.assertIsNone(extractor.words({"entities": [{"name": "person"}]}))

        async def board_words():
            return extractor.words(spec)
        old = extractor.vocabulary
        extractor.vocabulary = board_words
        self.addCleanup(setattr, extractor, "vocabulary", old)
        Stub.asked.clear()
        got = self.run_on("Ana is a member of Sales; Ana likes Sales.", json.dumps({
            "entities": [{"name": "Ana", "type": "person"}, {"name": "Sales", "type": "unit"}],
            "relations": [{"subject": "Ana", "relation": "memberOf", "object": "Sales"},
                          {"subject": "Ana", "relation": "likes", "object": "Sales"}]}))
        sent = json.loads(Stub.asked[0]["messages"][0]["content"].split("\n", 1)[1].rsplit("\n", 1)[0])
        self.assertEqual(sent["entities"][0]["type"], ["person", "unit", "other"])
        self.assertEqual(sent["relations"][0]["relation"], ["memberOf"])
        self.assertEqual([e["relationship_name"] for e in got.edges], ["memberOf"])
        self.assertEqual(extractor.STATS["dropped_relation"], 1)

    def test_a_failed_reply_gives_an_empty_graph(self):
        got = self.run_on("text", "not json")
        self.assertEqual((got.nodes, got.edges, extractor.STATS["failed"]), ([], [], 1))


class Cascode(http.server.BaseHTTPRequestHandler):
    """Stands in for `cascode serve --skill skills/factcheck`: an answer per relation, and the requests it saw."""
    answers, seen = {}, []

    def log_message(self, *a): pass

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["content-length"])))
        Cascode.seen.append((self.path, self.headers.get("authorization"), req))
        got = Cascode.answers.get(req["raw"]["relation"], 500)
        if got == 500:
            self.send_error(500)
            return
        body = json.dumps(got).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.end_headers()
        self.wfile.write(body)


class FactCheckTest(unittest.TestCase):
    TEXT = "user: I adopted Max last spring. We moved to Lisbon. Max loves the beach."

    def setUp(self):
        httpd = http.server.HTTPServer(("127.0.0.1", 0), Cascode)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        for name, value in (("URL", f"http://127.0.0.1:{httpd.server_address[1]}"), ("TOKEN", "t0k"), ("_client", None)):
            self.addCleanup(setattr, factcheck, name, getattr(factcheck, name))
            setattr(factcheck, name, value)
        for k in factcheck.STATS:
            factcheck.STATS[k] = 0
        Cascode.seen = []

    def graph(self):
        nodes = [{"id": "i", "name": "I"}, {"id": "max", "name": "Max"}, {"id": "lisbon", "name": "Lisbon"}]
        edges = [{"source_node_id": a, "target_node_id": b, "relationship_name": r}
                 for a, r, b in (("i", "adopted", "max"), ("max", "lives in", "lisbon"), ("i", "moved to", "lisbon"),
                                 ("max", "loves", "lisbon"))]
        return Graph(nodes, edges)

    def test_only_a_confident_drop_removes_an_edge(self):
        Cascode.answers = {"adopted": {"status": "decided", "action": "keep_fact"},
                           "lives in": {"status": "decided", "action": "drop_fact"},
                           "moved to": {"status": "held", "action": "drop_fact"}}      # "loves": the service fails
        extract = factcheck.wrap(lambda content, model: asyncio.sleep(0, self.graph()))
        got = asyncio.run(extract(self.TEXT, Graph))
        self.assertEqual([e["relationship_name"] for e in got.edges], ["adopted", "moved to", "loves"])
        self.assertEqual(factcheck.STATS, {"asked": 4, "kept": 1, "dropped": 1, "held": 1, "failed": 1})

    def test_the_request_is_the_fact_and_the_sentences_naming_its_ends(self):
        Cascode.answers = {r: {"status": "decided", "action": "keep_fact"}
                           for r in ("adopted", "lives in", "moved to", "loves")}
        asyncio.run(factcheck.check(self.TEXT, self.graph()))
        path, auth, req = Cascode.seen[1]
        self.assertEqual((path, auth), ("/v1/s1/decide", "Bearer t0k"))
        self.assertEqual(req, {"raw": {"passage": "user: I adopted Max last spring. We moved to Lisbon. Max loves the beach.",
                                       "subject": "Max", "relation": "lives in", "object": "Lisbon"}})
        self.assertNotIn("label", json.dumps(Cascode.seen))           # nothing but the fact reaches a decision
        self.assertEqual(factcheck.passage("A dog. The cat sat. A cow in a field.", ["cat", "I"]), "The cat sat.")



class BoardSplit(unittest.TestCase):
    """board.py's parts that need no Cognee: a board split into items, and which fields are links."""

    def test_split_keeps_order_and_the_rest(self):
        from graphboard_cognee import board
        top, items = board.split("domain: d\nitems:\n  unit:\n    b: {title: B}\n    a: {title: A, partOf: b}\n  role:\n    r: {}\n")
        self.assertEqual(top, {"domain": "d"})
        self.assertEqual([(t, s) for t, s, _ in items], [("unit", "b"), ("unit", "a"), ("role", "r")])

    def test_links_name_items_only(self):
        from graphboard_cognee import board
        fields = {"title": "b", "partOf": "b", "uses": ["b", "elsewhere"], "teeth": 12,
                  "link_fields": {"partOf:b": {"share": 0.5}}}
        self.assertEqual(board.links("a", fields, {"a", "b"}),
                         [("partOf", "b", {"share": 0.5}), ("uses", "b", {})])
        self.assertEqual(board.links("a", {"partOf": "a"}, {"a"}), [])


if __name__ == "__main__":
    unittest.main()


class OntologyCatalog(unittest.TestCase):
    """The catalog's terms from an ontology's own file, without Cognee (graphboard_cognee/ontologies.py)."""
    UPPER = """@prefix u: <https://example.org/u/> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . @prefix skos: <http://www.w3.org/2004/02/skos/core#> .
@prefix o: <https://example.org/other/> .
u:Organization a owl:Class ; skos:prefLabel "Organization"@en ; skos:definition "A structured entity."@en .
u:Old a owl:Class ; owl:deprecated true .
u:isPartOf a owl:ObjectProperty ; rdfs:label "is part of" ; rdfs:domain u:Organization .
o:Mentioned a owl:Class ; rdfs:subClassOf u:Organization ."""
    LOWER = """@prefix l: <https://example.org/l/> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
l:Aggregate a owl:Class ; <http://www.w3.org/2000/01/rdf-schema#label> "aggregate" ."""
    BRIDGE = """@prefix u: <https://example.org/u/> . @prefix l: <https://example.org/l/> .
u:Organization <http://www.w3.org/2000/01/rdf-schema#subClassOf> l:Aggregate ."""

    def sources(self):
        return [{"prefix": "u", "namespace": "https://example.org/u/", "role": "ontology", "text": self.UPPER},
                {"prefix": "l", "namespace": "https://example.org/l/", "role": "ontology", "text": self.LOWER},
                {"prefix": "ul", "role": "bridge", "text": self.BRIDGE}]

    def test_only_an_ontologys_own_live_terms_are_catalogued(self):
        from graphboard_cognee import ontologies
        found = {t["name"]: t for t in ontologies.terms(self.UPPER, "turtle", "https://example.org/u/", "u",
                                                        {"u": "https://example.org/u/"})}
        self.assertEqual(sorted(found), ["u:Organization", "u:isPartOf"])
        self.assertEqual(found["u:Organization"]["definition"], "A structured entity.")
        self.assertEqual((found["u:isPartOf"]["kind"], found["u:isPartOf"]["domain"]), ("property", ["u:Organization"]))

    def test_a_bridge_adds_parents_across_ontologies(self):
        from graphboard_cognee import ontologies
        nodes, edges = ontologies.built(self.sources())
        terms = {v["name"]: v for kind, v in nodes.values() if kind == "term"}
        self.assertEqual(terms["u:Organization"]["parents"], ["l:Aggregate"])
        self.assertEqual([r for _, _, r, _ in edges], ["subClassOf"])
        self.assertEqual(sum(1 for kind, _ in nodes.values() if kind == "ontology"), 3)

    def test_every_listed_ontology_is_pinned(self):
        import ontologies
        found = ontologies.manifest()
        self.assertTrue(set(found["default"]) <= set(found["ontologies"]))
        for entry in [*found["ontologies"].values(), *found["bridges"].values()]:
            self.assertRegex(entry["sha256"], r"^[0-9a-f]{64}$")
            self.assertTrue(entry["url"].startswith(("https://", "http://")))
        for entry in found["mappings"].values():
            if entry.get("file"):
                self.assertTrue((ontologies.HERE / entry["file"]).is_file(), entry["file"])
            else:
                self.assertRegex(entry["sha256"], r"^[0-9a-f]{64}$")

    MAPPINGS = """# curie_map:
#   u: https://example.org/u/
#   l: https://example.org/l/
#   x: https://example.org/x/
# mapping_set_id: https://example.org/set
subject_id\tpredicate_id\tobject_id\tmapping_justification\tconfidence\tcomment
u:Organization\tskos:exactMatch\tx:Org\tsemapv:ManualMappingCuration\t0.95\tsame thing
u:Organization\tskos:broadMatch\tl:Aggregate\tsemapv:ManualMappingCuration\t0.9\t
u:isPartOf\tskos:exactMatch\tx:partOf\tsemapv:ManualMappingCuration\t0.5\ttoo unsure
u:isPartOf\tskos:closeMatch\tx:within\tsemapv:ManualMappingCuration\t\t
x:Unit\tskos:narrowMatch\tx:Team\tsemapv:ManualMappingCuration\t1.0\tneither side catalogued
"""

    def test_each_mapping_is_joined_to_the_terms_it_names(self):
        from graphboard_cognee import ontologies
        nodes, edges = ontologies.built([*self.sources(), {"prefix": "m", "role": "mappings", "text": self.MAPPINGS}])
        found = {v["name"]: v for kind, v in nodes.values() if kind == "mapping"}
        self.assertEqual(len(found), 5)
        first = found["u:Organization skos:exactMatch x:Org"]
        self.assertEqual((first["kind"], first["confidence"], first["object_iri"], first["set"]),
                         ("class", 0.95, "https://example.org/x/Org", "https://example.org/set"))
        self.assertEqual(found["u:isPartOf skos:closeMatch x:within"]["confidence"], None)
        self.assertEqual(found["x:Unit skos:narrowMatch x:Team"]["kind"], "")
        names = sorted(r for _, _, r, _ in edges)
        self.assertEqual(names.count("broadMatch"), 1)      # both terms catalogued: a direct edge too
        self.assertEqual(names.count("subject_id"), 4)      # every mapping whose subject is catalogued
        self.assertEqual(names.count("object_id"), 1)

    def test_only_sure_exact_broad_and_narrow_matches_become_axioms(self):
        from rdflib import Graph, URIRef
        from graphboard_cognee import ontologies
        nodes, _ = ontologies.built([*self.sources(), {"prefix": "m", "role": "mappings", "text": self.MAPPINGS}])
        g = Graph().parse(data=ontologies.equivalences([v for k, v in nodes.values() if k == "mapping"]),
                          format="turtle")
        u, l, x = "https://example.org/u/", "https://example.org/l/", "https://example.org/x/"
        owl, rdfs = "http://www.w3.org/2002/07/owl#", "http://www.w3.org/2000/01/rdf-schema#"
        self.assertEqual(set(g), {(URIRef(u + "Organization"), URIRef(owl + "equivalentClass"), URIRef(x + "Org")),
                                  (URIRef(u + "Organization"), URIRef(rdfs + "subClassOf"), URIRef(l + "Aggregate"))})

"""The extractor without Cognee, against a stand-in NuExtract server."""
import asyncio
import http.server
import json
import threading
import logging
import unittest

from graphboard_cognee import extractor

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

    def test_a_failed_reply_gives_an_empty_graph(self):
        got = self.run_on("text", "not json")
        self.assertEqual((got.nodes, got.edges, extractor.STATS["failed"]), ([], [], 1))


if __name__ == "__main__":
    unittest.main()

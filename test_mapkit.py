import asyncio, contextlib, http.server, io, unittest.mock, json, os, re, shutil, time, tempfile, threading, unittest, urllib.error, urllib.parse, urllib.request
from pathlib import Path

import yaml

import dashboard
import mapkit

HERE = Path(__file__).parent
EXAMPLE = HERE / "examples/fernhill"


class MapTest(unittest.TestCase):
    def test_example_is_clean(self):
        data = mapkit.build(EXAMPLE)
        self.assertEqual(data["problems"], [])
        self.assertTrue(any(e["status"] == "found" for i in data["items"] for e in i["evidence"]))

    def test_types_use_the_vocabulary(self):
        pack = mapkit.load_pack("business")
        terms = {t["iri"] for t in yaml.safe_load((pack["folder"] / "ontology/vocabulary.yaml").read_text())["terms"]}
        self.assertEqual({t["term"] for t in pack["types"].values()} - terms, set())

    def test_edits_are_all_or_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            folder = mapkit.new_client(d, "Acme")
            (folder / "material/a.md").write_text("Dee does the invoices.\nSam fits.\n")
            q = lambda n, text: f'stated | material/a.md:L{n} | "{text}"'
            done, new, _ = mapkit.edit_map(folder, [
                {"set": "invoice", "type": "activity", "title": "Invoice", "evidence": [q(1, "Dee does the invoices")]},
                {"set": "fit", "type": "activity", "title": "Fit", "flowsTo": "invoice", "evidence": [q(2, "Sam fits")]},
                {"ask": "Who chases payment?", "about": "invoice"}])
            self.assertEqual(new, [])
            self.assertEqual(len(done), 3)
            saved = (folder / "map.yaml").read_text()
            # A bad quote, or dropping an item something points to, writes nothing.
            for bad in ([{"set": "fit", "add_evidence": [q(2, "Sam paints")]}], [{"drop": "invoice"}]):
                self.assertNotEqual(mapkit.edit_map(folder, bad)[1], [])
                self.assertEqual((folder / "map.yaml").read_text(), saved)
            self.assertEqual(mapkit.edit_map(folder, [{"set": "fit", "title": "Fit the kitchen"}], dry_run=True)[1], [])
            self.assertEqual((folder / "map.yaml").read_text(), saved)
            with self.assertRaises(ValueError):
                mapkit.edit_map(folder, [{"set": "new-thing", "title": "no type"}])
            # From a file, as the dashboard's chat must (it cannot approve heredocs).
            (folder / ".mapkit").mkdir()
            (folder / ".mapkit/changes.yaml").write_text("- {set: fit, description: Sam fits.}\n")
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(mapkit.main(["edit", str(folder), "--dry-run", ".mapkit/changes.yaml"]), 0)
                self.assertNotIn("Sam fits.", (folder / "map.yaml").read_text())
                self.assertEqual(mapkit.main(["edit", str(folder), ".mapkit/changes.yaml"]), 0)
            self.assertIn("Sam fits.", (folder / "map.yaml").read_text())
            mapkit.edit_map(folder, [{"answered": "Who chases"}, {"set": "fit", "flowsTo": None}, {"drop": "invoice"}])
            data = mapkit.build(folder)
            self.assertEqual((data["questions"], [i["id"] for i in data["items"]], data["problems"]), ([], ["fit"], []))

    def test_what_if_pages_are_listed(self):
        ifs = mapkit.what_ifs(EXAMPLE)
        self.assertEqual(ifs[0]["path"], "analysis/what-if-labour.md")
        self.assertTrue(ifs[0]["question"].startswith("What if") and ifs[0]["answer"].startswith("£"))

    def test_fetch_saves_a_page_and_refuses_this_network(self):
        with self.assertRaises(ValueError):
            mapkit.fetch(tempfile.gettempdir(), "http://127.0.0.1:9/")
        with self.assertRaises(ValueError):
            mapkit.fetch(tempfile.gettempdir(), "file:///etc/passwd")
        page = ("<html><head><title>Acme Remodeling</title><script>var x=1</script></head><body><nav>Home</nav>"
                "<h1>Kitchens since 1998</h1><p>Free estimates within 48 hours.</p>" + "".join(f"<p>We built kitchen number {n}.</p>" for n in range(20)))
        handler = type("H", (http.server.BaseHTTPRequestHandler,), {"log_message": lambda *a: None, "do_GET": lambda self: (
            self.send_response(200 if self.path != "/robots.txt" else 404), self.send_header("Content-Type", "text/html"),
            self.end_headers(), self.wfile.write(page.encode()))})
        httpd = http.server.HTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.shutdown)
        with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(mapkit, "public", lambda host: None):
            path = mapkit.fetch(d, f"http://127.0.0.1:{httpd.server_address[1]}/about?x=1")
            lines = path.read_text().splitlines()
            self.assertEqual(lines[0], "# Acme Remodeling")
            self.assertEqual(lines[4:7], ["Home", "Kitchens since 1998", "Free estimates within 48 hours."])
            self.assertNotIn("var x", path.read_text())
            self.assertEqual(mapkit.verify(Path(d).resolve(), f"{path.relative_to(d)}:L7", '"Free estimates within 48 hours."'), "found")

    def test_web_only_while_prospecting_with_public_material(self):
        with tempfile.TemporaryDirectory() as d:
            folder = mapkit.new_client(d, "Acme", website="acme.example")
            self.assertEqual(yaml.safe_load((folder / "client.yaml").read_text())["website"], "https://acme.example")
            (folder / "material/public").mkdir()
            (folder / "material/public/page.md").write_text("x")
            self.assertTrue(mapkit.web_allowed(folder))
            (folder / "material/jobs.csv").write_text("theirs")
            self.assertFalse(mapkit.web_allowed(folder))

    def test_numbers_show_their_units(self):
        figure = mapkit.load_pack("business")["module"].figure
        self.assertEqual([figure("400000", "GBP"), figure("16", "% on cost"), figure("1.330", "times"), figure("about 30")],
                         ["£400,000", "16% on cost", "1.33 times", "about 30"])

    def test_core_names_no_pack_terms(self):
        # The core must work for any pack: business types and relations live only in packs/business.
        pack = mapkit.load_pack("business")
        words = set(pack["types"]) | set(pack["relations"])
        for name in ("mapkit.py", "dashboard.py", "page.html"):
            text = (HERE / name).read_text()
            self.assertEqual([w for w in sorted(words) if re.search(rf"['\"]{w}['\"]", text)], [], name)

    def test_unknown_pack_is_a_problem(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "client.yaml").write_text("pack: ../../etc\n")
            self.assertTrue(any("pack" in p for p in mapkit.build(d)["problems"]))

    def test_changed_source_is_caught(self):
        with tempfile.TemporaryDirectory() as d:
            copy = Path(d) / "p"
            shutil.copytree(EXAMPLE, copy)
            (copy / "material/interview.md").write_text("nothing here\n")
            self.assertTrue(any("quote not found" in p for p in mapkit.build(copy)["problems"]))

    def test_cannot_cite_outside_the_folder(self):
        self.assertEqual(mapkit.verify(EXAMPLE.resolve(), "../../mapkit.py:L1", '"#!"'), "missing")

    def test_client_text_cannot_close_the_script(self):
        page = mapkit.render({"title": "<x>", "problems": [], "items": [{"title": "</script><script>alert(1)</script>"}]})
        self.assertNotIn("<script>alert(1)", page)

    def test_a_saved_note_can_be_cited_and_questions_are_listed(self):
        with tempfile.TemporaryDirectory() as d:
            folder = mapkit.new_client(d, "Acme")
            self.assertIn("SKILL.md", (folder / "CLAUDE.md").read_text())
            note = mapkit.save_note(folder, "Dee does the invoicing now,\nnot Sian.", "the operator")
            self.assertEqual(mapkit.verify(folder.resolve(), f"notes/{note.name}:L3", '"Dee does the invoicing"'), "found")
            self.assertNotEqual(mapkit.save_note(folder, "again"), note)
            with contextlib.redirect_stdout(io.StringIO()):
                mapkit.main(["note", str(folder), "--from", "a call", "Sam fits on Fridays."])
            self.assertIn("Sam fits on Fridays.", "".join(p.read_text() for p in (folder / "notes").glob("2*.md")))
            (folder / "map.yaml").write_text(yaml.safe_dump({"items": {"role": {"office": {
                "title": "Office", "evidence": [f'stated | notes/{note.name}:L3-4 | "Dee does the invoicing now, not Sian."']}}},
                "questions": [{"about": "office", "ask": "Who approves a quote?"}, {"about": "nobody", "ask": "x"}, {"about": "office"}]}))
            data = mapkit.build(folder)
            self.assertEqual(data["questions"][0], ["office", "Who approves a quote?"])
            self.assertEqual(len([p for p in data["problems"] if "question" in p]), 2, data["problems"])
            self.assertFalse(any("quote not found" in p for p in data["problems"]))


class GeneralMapTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = mapkit.new_client(self.tmp.name, "A system", pack="general")
        note = mapkit.save_note(self.folder, "The shop needs the till. The till needs power.\nPower costs 40 a week.")
        self.q = lambda n, words: f'stated | notes/{note.name}:L{n} | "{words}"'

    def grow(self):
        item = lambda name, **more: {"set": name, "type": "part", "evidence": [self.q(3, "The shop needs the till")], **more}
        return mapkit.edit_map(self.folder, [
            {"define_type": "part", "term": "schema:Thing"},
            {"define_relation": "feeds", "labels": ["Feeds", "Fed by"], "affects": "target"},
            item("power", feeds="till", cost="40"), item("till"), item("shop", needs="till")])

    def test_a_map_grows_its_own_ontology(self):
        self.assertEqual(mapkit.build(self.folder)["problems"], [])
        self.assertEqual(self.grow()[1], [])
        data = mapkit.build(self.folder)
        self.assertEqual((data["problems"], len(data["items"])), ([], 3))
        for bad in ([{"drop_type": "part"}], [{"drop_relation": "feeds"}], [{"define_type": "slot"}], [{"set": "x", "type": "unheard"}]):
            try:
                self.assertNotEqual(mapkit.edit_map(self.folder, bad)[1], [], bad)
            except ValueError:
                pass
        self.assertEqual(len(mapkit.build(self.folder)["items"]), 3)

    def test_a_pack_may_be_only_a_list_of_types(self):
        with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(mapkit, "PACKS", Path(d).resolve()):
            (Path(d) / "tiny").mkdir()
            (Path(d) / "tiny/pack.yaml").write_text("types: [cat, dog]\n")
            mapkit.load_pack.cache_clear()
            self.addCleanup(mapkit.load_pack.cache_clear)
            pack = mapkit.load_pack("tiny")
            self.assertEqual((sorted(pack["types"]), pack["relations"], pack["gaps"]([])), (["cat", "dog"], {}, []))

    def test_the_graph_is_exported_traversed_and_queried(self):
        import graph
        self.grow()
        nodes = [json.loads(l) for l in (self.folder / "graph/nodes.jsonl").read_text().splitlines()]
        self.assertEqual(next(n for n in nodes if n["id"] == "power")["fields"]["cost"], 40)
        self.assertEqual(len((self.folder / "graph/edges.jsonl").read_text().splitlines()), 2)
        # Power feeds the till (carries to the target); the shop needs it (carries to the source).
        self.assertEqual([i["id"] for i, _, _ in graph.impact(self.folder, "power")[0]], ["till", "shop"])
        self.assertEqual(graph.impact(self.folder, "shop")[0], [])
        self.assertIn("power feeds till", graph.context(self.folder, "till"))
        self.assertEqual(graph.query(self.folder, "SELECT ?x WHERE { ?x mk:cost ?c FILTER(?c > 30) }"), "x\npower")
        self.assertEqual(graph.query(self.folder, "ASK { item:shop mk:needs item:till . item:till a schema:Thing }"), "yes")
        for outward in ("SELECT * WHERE { SERVICE <http://example.com/> { ?s ?p ?o } }",
                        "SELECT * WHERE { SERVICE #x\n <http://example.com/> { ?s ?p ?o } }",
                        "SELECT * FROM <file:///etc/passwd> WHERE { ?s ?p ?o }", "LOAD <http://example.com/>"):
            with self.assertRaises(ValueError):
                graph.query(self.folder, outward)

    def test_web_goes_off_with_private_files_unless_switched_on(self):
        self.assertTrue(mapkit.web_allowed(self.folder))
        (self.folder / "material/theirs.txt").write_text("x")
        self.assertFalse(mapkit.web_allowed(self.folder))
        (self.folder / "client.yaml").write_text("pack: general\nweb: true\n")
        self.assertTrue(mapkit.web_allowed(self.folder))

    def test_a_general_chat_has_no_shell_or_file_tools(self):
        import chat
        args, _ = chat.command(self.folder, "claude", "hello", "haiku")
        self.assertEqual(args[args.index("--tools") + 1], "WebSearch")
        self.assertIn("--strict-mcp-config", args)
        self.assertFalse(any(a.startswith(("Bash", "Read", "Edit", "Write")) for a in args))

    def test_mcp_server_edits_through_the_checks_and_says_why_it_refuses(self):
        from mcp import Client
        import mcp_server
        async def run():
            async with Client(mcp_server.server(self.folder)) as client:
                async def call(name, **args):
                    result = await client.call_tool(name, args)
                    return result.is_error, result.content[0].text
                bad = await call("edit", changes=[{"set": "a", "type": "slot", "evidence": [self.q(3, "never said")]}])
                good = await call("edit", changes=[{"set": "a", "type": "slot", "evidence": ["recalled | model | a guess"]}])
                outside = await call("read", path="../catalog/map.yaml")
                found = await call("catalog_find", words="vocabularies")
                (self.folder / "material/theirs.txt").write_text("x")
                private = await call("catalog_add", changes=[])
                return bad, good, outside, found, private
        bad, good, outside, found, private = asyncio.run(run())
        self.assertIn("quote not found", bad[1])
        self.assertIn("written", good[1])
        self.assertTrue(outside[0] and "no file" in outside[1], outside)
        self.assertIn("ontology-sources", found[1])
        self.assertTrue(private[0] and "private" in private[1], private)

    def test_the_seed_catalog_is_clean(self):
        self.assertEqual(mapkit.build(HERE / "catalogs/seed")["problems"], [])


class DashboardTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / "secret.txt").write_text("not a client file")
        self.httpd = dashboard.server(self.root, 0)
        # Port 0 picks a free one; the handler compares Host against it.
        self.base = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.tmp.cleanup()

    def call(self, path, form=None, headers=None):
        data = urllib.parse.urlencode(form).encode() if form is not None else None
        try:
            with urllib.request.urlopen(urllib.request.Request(self.base + path, data, headers or {})) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as error:
            return error.code, error.read().decode()

    def test_add_a_prospect_and_keep_notes(self):
        status, body = self.call("/new", {"name": "Acme <Joinery>"})
        self.assertEqual(status, 200)
        self.assertIn("Acme &lt;Joinery&gt;", body)
        self.call("/c/acme-joinery/notes", {"notes": "they use a whiteboard"})
        self.call("/c/acme-joinery/info", {"stage": "consulted", "contact": "Sam", "next_step": "call"})
        self.assertEqual(yaml.safe_load((self.root / "acme-joinery/client.yaml").read_text())["pack"], "business")
        self.assertIn("whiteboard", (self.root / "acme-joinery/notes/consultation.md").read_text())
        self.assertIn("consulted", self.call("/")[1])

    def test_start_a_blank_map(self):
        status, body = self.call("/new", {"pack": "general", "name": ""})
        self.assertEqual(status, 200)
        self.assertIn("What would you like to map?", body)
        self.assertTrue((self.root / "catalog/map.yaml").is_file())
        folder = next(p for p in self.root.iterdir() if p.name.startswith("map-"))
        self.assertEqual(self.call(f"/c/{folder.name}/map")[0], 200)
        self.assertIn("Web research", self.call(f"/c/{folder.name}")[1])

    def test_stays_inside_the_client_folder(self):
        self.call("/new", {"name": "Acme"})
        self.assertEqual(self.call("/c/acme/file/..%2Fsecret.txt")[0], 404)
        self.assertEqual(self.call("/c/..")[0], 404)

    def test_chat_runs_claude_in_the_folder(self):
        self.call("/new", {"name": "Acme"})
        fake = self.root / "bin" / "claude"
        fake.parent.mkdir()
        # A stand-in for claude: answers in its stream-json format, and records where and how it was run.
        fake.write_text("""#!/usr/bin/env python3
import json, os, sys
open("ran.txt", "w").write(os.getcwd() + "\\n" + " ".join(sys.argv[1:]))
for e in ({"type": "assistant", "message": {"content": [{"type": "text", "text": "Here is what I'd add."},
          {"type": "tool_use", "name": "Bash", "input": {"command": "mapkit.py edit . --dry-run <<EOF"}}]}},
          {"type": "result", "session_id": "s-1", "total_cost_usd": 0.01, "duration_ms": 1200}):
    print(json.dumps(e), flush=True)
""")
        fake.chmod(0o755)
        self.addCleanup(os.environ.__setitem__, "PATH", os.environ["PATH"])
        os.environ["PATH"] = f"{fake.parent}:{os.environ['PATH']}"
        send = lambda headers: urllib.request.Request(self.base + "/c/acme/chat/send", json.dumps({"message": "Map overview.md"}).encode(),
                                                     {"Content-Type": "application/json", **headers})
        with self.assertRaises(urllib.error.HTTPError):
            urllib.request.urlopen(send({}))
        urllib.request.urlopen(send({"X-Mapkit": "1"}))
        for _ in range(50):
            log = json.loads(self.call("/c/acme/chat/log?after=0")[1])
            if not log["busy"] and any(e["who"] == "cost" for e in log["entries"]):
                break
            time.sleep(0.1)
        self.assertEqual([e["who"] for e in log["entries"]], ["you", "claude", "tool", "cost"])
        self.assertEqual(log["entries"][2]["text"], "checked changes (dry run)")
        self.assertEqual((self.root / "acme/.mapkit/session").read_text(), "s-1")
        ran = (self.root / "acme/ran.txt").read_text()
        self.assertTrue(ran.startswith(str(self.root / "acme")) and "WebFetch" in ran)
        self.assertEqual(self.call("/c/acme/chat")[0], 200)

    def test_refuses_other_sites(self):
        self.assertEqual(self.call("/new", {"name": "x"}, {"Origin": "http://evil.example"})[0], 403)
        self.assertEqual(self.call("/", headers={"Host": "evil.example"})[0], 403)


if __name__ == "__main__":
    unittest.main()

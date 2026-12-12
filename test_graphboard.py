import asyncio, subprocess, contextlib, http.server, io, unittest.mock, json, os, re, shutil, sys, time, tempfile, threading, unittest, urllib.error, urllib.parse, urllib.request
from pathlib import Path

import yaml

import dashboard
import graphboard

HERE = Path(__file__).parent
EXAMPLE = HERE / "examples/fernhill"


class MapTest(unittest.TestCase):
    def test_example_is_clean(self):
        data = graphboard.build(EXAMPLE)
        self.assertEqual(data["problems"], [])
        self.assertTrue(any(e["status"] == "found" for i in data["items"] for e in i["evidence"]))

    def test_types_use_the_vocabulary(self):
        pack = graphboard.load_pack("business")
        terms = {t["iri"] for t in yaml.safe_load((pack["folder"] / "ontology/vocabulary.yaml").read_text())["terms"]}
        own = yaml.safe_load((pack["folder"] / "pack.yaml").read_text())["types"]
        self.assertEqual({t["term"] for t in own.values()} - terms, set())

    def test_edits_are_all_or_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Acme")
            (folder / "material/a.md").write_text("Dee does the invoices.\nSam fits.\n")
            q = lambda n, text: f'stated | material/a.md:L{n} | "{text}"'
            done, new, _ = graphboard.edit_map(folder, [
                {"set": "invoice", "type": "activity", "title": "Invoice", "evidence": [q(1, "Dee does the invoices")]},
                {"set": "fit", "type": "activity", "title": "Fit", "flowsTo": "invoice", "evidence": [q(2, "Sam fits")]},
                {"ask": "Who chases payment?", "about": "invoice"}])
            self.assertEqual(new, [])
            self.assertEqual(len(done), 3)
            saved = (folder / "board.yaml").read_text()
            # A bad quote, or dropping an item something points to, writes nothing.
            for bad in ([{"set": "fit", "add_evidence": [q(2, "Sam paints")]}], [{"drop": "invoice"}]):
                self.assertNotEqual(graphboard.edit_map(folder, bad)[1], [])
                self.assertEqual((folder / "board.yaml").read_text(), saved)
            self.assertEqual(graphboard.edit_map(folder, [{"set": "fit", "title": "Fit the kitchen"}], dry_run=True)[1], [])
            self.assertEqual((folder / "board.yaml").read_text(), saved)
            with self.assertRaises(ValueError):
                graphboard.edit_map(folder, [{"set": "new-thing", "title": "no type"}])
            # From a file, as the dashboard's chat must (it cannot approve heredocs).
            (folder / ".graphboard").mkdir()
            (folder / ".graphboard/changes.yaml").write_text("- {set: fit, description: Sam fits.}\n")
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(graphboard.main(["edit", str(folder), "--dry-run", ".graphboard/changes.yaml"]), 0)
                self.assertNotIn("Sam fits.", (folder / "board.yaml").read_text())
                self.assertEqual(graphboard.main(["edit", str(folder), ".graphboard/changes.yaml"]), 0)
            self.assertIn("Sam fits.", (folder / "board.yaml").read_text())
            graphboard.edit_map(folder, [{"answered": "Who chases"}, {"set": "fit", "flowsTo": None}, {"drop": "invoice"}])
            data = graphboard.build(folder)
            self.assertEqual((data["questions"], [i["id"] for i in data["items"]], data["problems"]), ([], ["fit"], []))

    def test_what_if_pages_are_listed(self):
        ifs = graphboard.what_ifs(EXAMPLE)
        self.assertEqual(ifs[0]["path"], "analysis/what-if-labour.md")
        self.assertTrue(ifs[0]["question"].startswith("What if") and ifs[0]["answer"].startswith("£"))

    def test_fetch_saves_a_page_and_refuses_this_network(self):
        with self.assertRaises(ValueError):
            graphboard.fetch(tempfile.gettempdir(), "http://127.0.0.1:9/")
        with self.assertRaises(ValueError):
            graphboard.fetch(tempfile.gettempdir(), "file:///etc/passwd")
        page = ("<html><head><title>Acme Remodeling</title><script>var x=1</script></head><body><nav>Home</nav>"
                "<h1>Kitchens since 1998</h1><p>Free estimates within 48 hours.</p>" + "".join(f"<p>We built kitchen number {n}.</p>" for n in range(20)))
        handler = type("H", (http.server.BaseHTTPRequestHandler,), {"log_message": lambda *a: None, "do_GET": lambda self: (
            self.send_response(200 if self.path != "/robots.txt" else 404), self.send_header("Content-Type", "text/html"),
            self.end_headers(), self.wfile.write(page.encode()))})
        httpd = http.server.HTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.shutdown)
        with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(graphboard, "public", lambda host: None):
            path = graphboard.fetch(d, f"http://127.0.0.1:{httpd.server_address[1]}/about?x=1")
            lines = path.read_text().splitlines()
            self.assertEqual(lines[0], "# Acme Remodeling")
            self.assertEqual(lines[4:7], ["Home", "Kitchens since 1998", "Free estimates within 48 hours."])
            self.assertNotIn("var x", path.read_text())
            self.assertEqual(graphboard.verify(Path(d).resolve(), f"{path.relative_to(d)}:L7", '"Free estimates within 48 hours."'), "found")

    def test_web_only_while_prospecting_with_public_material(self):
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Acme", website="acme.example")
            self.assertEqual(yaml.safe_load((folder / "client.yaml").read_text())["website"], "https://acme.example")
            (folder / "material/public").mkdir()
            (folder / "material/public/page.md").write_text("x")
            self.assertTrue(graphboard.web_allowed(folder))
            (folder / "material/jobs.csv").write_text("theirs")
            self.assertFalse(graphboard.web_allowed(folder))

    def test_numbers_show_their_units(self):
        figure = graphboard.load_pack("business")["module"].figure
        self.assertEqual([figure("400000", "GBP"), figure("16", "% on cost"), figure("1.330", "times"), figure("about 30")],
                         ["£400,000", "16% on cost", "1.33 times", "about 30"])

    def test_core_names_no_pack_terms(self):
        # The core must work for any pack: business types and relations live only in packs/business.
        pack = graphboard.load_pack("business")
        core = yaml.safe_load((HERE / "core.yaml").read_text())   # what every board has is the core's to name
        words = (set(pack["types"]) | set(pack["relations"])) - set(core["types"]) - set(core["relations"])
        for name in ("graphboard.py", "dashboard.py", "page.html"):
            text = (HERE / name).read_text()
            self.assertEqual([w for w in sorted(words) if re.search(rf"['\"]{w}['\"]", text)], [], name)

    def test_unknown_pack_is_a_problem(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "client.yaml").write_text("pack: ../../etc\n")
            self.assertTrue(any("pack" in p for p in graphboard.build(d)["problems"]))

    def test_changed_source_is_caught(self):
        with tempfile.TemporaryDirectory() as d:
            copy = Path(d) / "p"
            shutil.copytree(EXAMPLE, copy)
            (copy / "material/interview.md").write_text("nothing here\n")
            self.assertTrue(any("quote not found" in p for p in graphboard.build(copy)["problems"]))

    def test_cannot_cite_outside_the_folder(self):
        self.assertEqual(graphboard.verify(EXAMPLE.resolve(), "../../graphboard.py:L1", '"#!"'), "missing")

    def test_client_text_cannot_close_the_script(self):
        page = graphboard.render({"title": "<x>", "problems": [], "items": [{"title": "</script><script>alert(1)</script>"}]})
        self.assertNotIn("<script>alert(1)", page)

    def test_a_saved_note_can_be_cited_and_questions_are_listed(self):
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Acme")
            self.assertIn("SKILL.md", (folder / "CLAUDE.md").read_text())
            note = graphboard.save_note(folder, "Dee does the invoicing now,\nnot Sian.", "the operator")
            self.assertEqual(graphboard.verify(folder.resolve(), f"notes/{note.name}:L3", '"Dee does the invoicing"'), "found")
            self.assertNotEqual(graphboard.save_note(folder, "again"), note)
            with contextlib.redirect_stdout(io.StringIO()):
                graphboard.main(["note", str(folder), "--from", "a call", "Sam fits on Fridays."])
            self.assertIn("Sam fits on Fridays.", "".join(p.read_text() for p in (folder / "notes").glob("2*.md")))
            (folder / "board.yaml").write_text(yaml.safe_dump({"items": {"role": {"office": {
                "title": "Office", "evidence": [f'stated | notes/{note.name}:L3-4 | "Dee does the invoicing now, not Sian."']}}},
                "questions": [{"about": "office", "ask": "Who approves a quote?"}, {"about": "nobody", "ask": "x"}, {"about": "office"}]}))
            data = graphboard.build(folder)
            self.assertEqual(data["questions"][0], ["office", "Who approves a quote?"])
            self.assertEqual(len([p for p in data["problems"] if "question" in p]), 2, data["problems"])
            self.assertFalse(any("quote not found" in p for p in data["problems"]))


class GeneralMapTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(self.tmp.name, "A system", pack="general")
        note = graphboard.save_note(self.folder, "The shop needs the till. The till needs power.\nPower costs 40 a week.")
        self.q = lambda n, words: f'stated | notes/{note.name}:L{n} | "{words}"'

    def grow(self):
        item = lambda name, **more: {"set": name, "type": "part", "evidence": [self.q(3, "The shop needs the till")], **more}
        return graphboard.edit_map(self.folder, [
            {"define_type": "part", "term": "schema:Thing"},
            {"define_relation": "feeds", "labels": ["Feeds", "Fed by"], "affects": "target"},
            item("power", feeds="till", cost="40"), item("till"), item("shop", needs="till")])

    def test_a_map_grows_its_own_ontology(self):
        self.assertEqual(graphboard.build(self.folder)["problems"], [])
        self.assertEqual(self.grow()[1], [])
        data = graphboard.build(self.folder)
        self.assertEqual((data["problems"], len(data["items"])), ([], 3))
        for bad in ([{"drop_type": "part"}], [{"drop_relation": "feeds"}], [{"define_type": "slot"}], [{"set": "x", "type": "unheard"}]):
            try:
                self.assertNotEqual(graphboard.edit_map(self.folder, bad)[1], [], bad)
            except ValueError:
                pass
        self.assertEqual(len(graphboard.build(self.folder)["items"]), 3)

    def test_a_pack_may_be_only_a_list_of_types(self):
        with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(graphboard, "PACKS", Path(d).resolve()):
            (Path(d) / "tiny").mkdir()
            (Path(d) / "tiny/pack.yaml").write_text("types: [cat, dog]\n")
            graphboard.load_pack.cache_clear()
            self.addCleanup(graphboard.load_pack.cache_clear)
            pack = graphboard.load_pack("tiny")
            core = yaml.safe_load((HERE / "core.yaml").read_text())["types"]
            self.assertEqual((sorted(set(pack["types"]) - set(core)), pack["gaps"]([])), (["cat", "dog"], []))
            self.assertIn("partOf", pack["relations"])
            self.assertNotIn("fills", pack["relations"])      # a module's word, not every board's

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
        self.assertTrue(graphboard.web_allowed(self.folder))
        (self.folder / "material/theirs.txt").write_text("x")
        self.assertFalse(graphboard.web_allowed(self.folder))
        (self.folder / "client.yaml").write_text("pack: general\nweb: true\n")
        self.assertTrue(graphboard.web_allowed(self.folder))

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
                good = await call("edit", changes=[{"set": "a", "type": "slot", "evidence": [self.q(3, "The shop needs the till")]},
                                                   {"set": "b", "type": "slot", "evidence": ["recalled | model | a guess"]}])
                outside = await call("read", path="../catalog/board.yaml")
                found = await call("catalog_find", words="vocabularies")
                (self.folder / "material/theirs.txt").write_text("x")
                private = await call("catalog_add", changes=[])
                return bad, good, outside, found, private
        bad, good, outside, found, private = asyncio.run(run())
        self.assertIn("quote not found", bad[1])
        self.assertIn("saved: added slot a", good[1])
        self.assertIn("waiting for the user", good[1])
        self.assertEqual([i["id"] for i in graphboard.build(self.folder)["items"]], ["a"])
        self.assertTrue(outside[0] and "no file" in outside[1], outside)
        self.assertIn("ontology-sources", found[1])
        self.assertTrue(private[0] and "private" in private[1], private)

    def test_a_relation_can_carry_its_own_proof(self):
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Acme")
            (folder / "material/a.md").write_text("Dee does the invoices.\nSam fits after invoicing.\n")
            q = lambda n, text: f'stated | material/a.md:L{n} | "{text}"'
            done, new, _ = graphboard.edit_map(folder, [
                {"set": "invoice", "type": "activity", "title": "Invoice", "evidence": [q(1, "Dee does the invoices")]},
                {"set": "fit", "type": "activity", "title": "Fit", "flowsTo": "invoice", "evidence": [q(2, "Sam fits")],
                 "proof": {"flowsTo": q(2, "Sam fits after invoicing")}}])
            self.assertEqual(new, [])
            items = {i["id"]: i for i in graphboard.build(folder)["items"]}
            self.assertEqual(items["fit"]["edge_proof"]["flowsTo:invoice"]["status"], "found")
            self.assertEqual(items["invoice"]["edge_proof"], {})
            bad = graphboard.edit_map(folder, [{"set": "fit", "proof": {"flowsTo": q(2, "Sam paints")}}])[1]
            self.assertNotEqual(bad, [])

    def test_extraction_stages_without_a_model(self):
        import extract
        self.assertEqual(extract.candidates("- Sian Hollis (managing director), Mark Hollis"),
                         ["managing director", "Mark Hollis", "Sian Hollis"])
        self.assertEqual(extract.candidates("Showroom open Tuesday to Saturday."), [])       # days are not things
        self.assertEqual(extract.candidates("| Surveyor | 0 | surveys are done by the designers |")[0], "Surveyor")
        self.assertEqual(extract.candidates("Owen and Priya design.", ), ["Priya", "Owen"])
        said = extract.meanings({"person": {"term": "foaf:Person"}, "thing": {"term": "mk:thing"}})
        self.assertIn("person", said["person"].lower())
        self.assertEqual(said["thing"], "a thing")
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Acme")
            (folder / "material/a.md").write_text("Dee Grant does the invoices.\n")
            asked = []
            def ask(state, questions):
                asked.append((state["words"], sorted(questions)))
                return ({n: 0.99 if n in ("gate", "person") else 0.01 for n in questions}, "m")
            out = extract.run(folder, folder / "material/a.md", ask)
            self.assertEqual([c["title"] for c in out["changes"]], ["Dee Grant"])
            self.assertEqual(out["changes"][0]["type"], "person")
            self.assertEqual(graphboard.edit_map(folder, [{k: v for k, v in c.items() if not k.startswith("_")} for c in out["changes"]])[1], [])

    def test_extraction_first_tier_and_escalation(self):
        import extract
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Acme")
            (folder / "material/a.md").write_text("Dee Grant does the invoices for Stonecraft.\n")
            proposed = lambda texts, labels: [[("Dee Grant", "person", 0.99), ("Stonecraft", "organisation", 0.60)] for _ in texts]
            asked = []

            def ask(state, questions):
                asked.append(state["words"])
                yes = ("gate", "also") if state["words"] == "Dee Grant" else ("gate", "organisation")
                return ({n: 0.99 if n in yes else 0.01 for n in questions}, "m")
            out = extract.run(folder, folder / "material/a.md", ask, "none", proposed)
            self.assertEqual(asked, ["Dee Grant", "Stonecraft", "Stonecraft"])   # gate and check for both; the types only for Stonecraft
            self.assertEqual({c["title"]: c["_by"] for c in out["changes"]}, {"Dee Grant": "first tier, checked", "Stonecraft": "decision model"})
            self.assertEqual(out["tier1"], 1)
            held = extract.run(folder, folder / "material/a.md", None, "none", proposed)   # no decision model: the doubtful one waits
            self.assertEqual([c["title"] for c in held["held"]], ["Stonecraft"])

    def test_the_seed_catalog_is_clean(self):
        self.assertEqual(graphboard.build(HERE / "catalogs/seed")["problems"], [])


class SlotTest(unittest.TestCase):
    def verdicts(self, folder, slot):
        import compat
        return {c["id"]: c["verdict"] for c in compat.candidates(folder, slot)}

    def test_the_gear_example_is_judged_from_its_requirements(self):
        import compat
        folder = HERE / "examples/gears"
        self.assertEqual(graphboard.build(folder)["problems"], [])
        self.assertEqual(self.verdicts(folder, "driven-gear"), {"gear-a": "fits", "gear-b": "fails", "gear-c": "fails", "gear-d": "unknown"})
        found = {c["id"]: c for c in compat.candidates(folder, "driven-gear")}
        self.assertIn("module", found["gear-b"]["failures"][0])
        self.assertTrue(any("does not hold" in f for f in found["gear-c"]["failures"]))
        data = graphboard.build(folder)
        items = {i["id"]: i for i in data["items"]}
        self.assertEqual((items["mesh"]["values"]["centre_distance"], compat.connections(items)[0]["verdict"]), (54, "fits"))
        self.assertEqual(found["gear-d"]["unknowns"], ["pressure_angle"])

    def test_requirements_follow_the_connected_part_and_need_sources(self):
        import compat
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "x", pack="general")
            item = lambda name, **more: {"set": name, "type": "option", "evidence": ["recalled | model | test"], **more}
            self.assertEqual(graphboard.edit_map(folder, [
                item("shaft"), {**item("hole", requires={"bore": {"equals": "@shaft.size"}, "tags": {"has": ["a", "b"]}}), "type": "slot"},
                item("part", fills="hole", bore=8, tags=["a", "b", "c"])])[1], [])
            self.assertEqual(compat.candidates(folder, "hole")[0]["unknowns"], ["shaft's size"])
            graphboard.edit_map(folder, [{"set": "shaft", "size": 8}])
            found = compat.candidates(folder, "hole")[0]
            self.assertEqual((found["verdict"], found["unsourced"]), ("fits", ["bore", "tags"]))
            self.assertNotEqual(graphboard.edit_map(folder, [{"set": "hole", "requires": {"bore": {"near": 8}}}])[1], [])
            self.assertNotEqual(graphboard.edit_map(folder, [{"set": "part", "proof": {"bore": 'stated | notes/none.md:L1 | "8"'}}])[1], [])


class CoreTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(self.tmp.name, "x", pack="general")

    def item(self, name, type_="option", **more):
        return {"set": name, "type": type_, "evidence": ["recalled | model | test"], **more}

    def items(self):
        return {i["id"]: i for i in graphboard.build(self.folder)["items"]}

    def test_expressions_do_arithmetic_and_nothing_else(self):
        import expr
        self.assertEqual(expr.evaluate("sqrt(a * a) + max(1, @b.c)", lambda kind, name, prop: 3 if prop == "a" else 5), 8)
        for bad in ("__import__('os')", "a.b", "[x for x in a]", "open('f')", "lambda: 1", "a ** 999", "((((9 ** 12) ** 12) ** 12) ** 12) ** 12", "'x' * 9", "1/0"):
            with self.assertRaises(ValueError, msg=bad):
                expr.evaluate(bad, lambda *a: 2)

    def test_values_derive_roll_up_and_say_what_is_missing(self):
        part = lambda name, **more: self.item(name, partOf="box", **more)
        self.assertEqual(graphboard.edit_map(self.folder, [
            self.item("box", derive={"mass": "sum(@<partOf.mass)", "double": "mass * 2"}), part("a", mass=2), part("b")])[1], [])
        self.assertNotIn("mass", self.items()["box"]["values"])
        self.assertTrue(any("b's mass" in text for _, text in graphboard.build(self.folder)["gaps"]))
        graphboard.edit_map(self.folder, [{"set": "b", "mass": 3.5}])
        self.assertEqual((self.items()["box"]["values"]["mass"], self.items()["box"]["fields"]["double"]), (5.5, "11"))
        for bad in ([{"set": "box", "mass": 1}], [{"set": "a", "derive": {"x": "y"}, "y": None}, {"set": "b", "derive": {"p": "q", "q": "p"}}],
                    [{"set": "b", "derive": {"z": "import os"}}]):
            self.assertNotEqual(graphboard.edit_map(self.folder, bad)[1], [], bad)

    def test_connections_are_judged_and_carry_change_both_ways(self):
        import compat, graph
        port = lambda name, of, volts: self.item(name, "port", portOf=of, volts=volts, requires={"volts": "@self.volts"})
        graphboard.edit_map(self.folder, [self.item("psu"), self.item("lamp"), port("out", "psu", 12), port("in", "lamp", 5),
                                      self.item("wire", "connection", joins=["out", "in"])])
        judged = compat.connections(self.items())[0]
        self.assertEqual(judged["verdict"], "fails")
        self.assertTrue(any("Wire".lower() in text.lower() and "fails" in text for _, text in graphboard.build(self.folder)["gaps"]))
        self.assertIn("lamp", [i["id"] for i, _, _ in graph.impact(self.folder, "psu")[0]])
        graphboard.edit_map(self.folder, [{"set": "in", "volts": 12}])
        self.assertEqual(compat.connections(self.items())[0]["verdict"], "fits")

    def test_rollup_sums_a_branch(self):
        import graph
        graphboard.edit_map(self.folder, [self.item("shop"), self.item("grid"), self.item("till", partOf="shop", needs="grid"),
                                      self.item("drawer", partOf="till")])
        text = graph.rollup(self.folder, "shop")
        self.assertIn("holds: 2 option", text)
        self.assertIn("points out by needs: grid", text)
        self.assertIn("1 parts not opened", text)
        self.assertNotIn("drawer (", text)

    def test_a_pack_tool_runs_through_the_checks(self):
        import modules
        folder = graphboard.new_client(self.tmp.name, "code", pack="software")
        (folder / "material/code").mkdir()
        (folder / "material/code/a.py").write_text("x = 1\n")
        self.assertIn("python (encoder)", modules.listing(folder))
        self.assertIn("saved: added module a-py", modules.run(folder, "python"))
        with self.assertRaises(ValueError):
            modules.run(folder, "nothing")


class LinkFieldsTest(unittest.TestCase):
    def test_a_link_carries_fields_through_export_query_and_rename(self):
        import graph
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "x", pack="general")
            item = lambda name, **more: {"set": name, "type": "thing", "evidence": ["recalled | model | test"], **more}
            self.assertEqual(graphboard.edit_map(folder, [{"define_type": "thing"}, item("b"),
                item("a", needs="b", link_fields={"needs:b": {"p": 0.9}})])[1], [])
            self.assertNotEqual(graphboard.edit_map(folder, [{"set": "a", "link_fields": {"needs:zz": {"p": 1}}}])[1], [])
            self.assertEqual(graphboard.edit_map(folder, [{"rename": "b", "to": "c"}])[1], [])
            self.assertEqual(graph.load(folder)[2], [{"source": "a", "relation": "needs", "target": "c", "fields": {"p": 0.9}}])
            self.assertEqual(graph.query(folder, "SELECT ?p WHERE { ?l mk:p ?p }"), "p\n0.9")


class AnswerTest(unittest.TestCase):
    def test_registered_queries_answer_in_the_wires_shape_and_leave_the_rest(self):
        import answers
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "x", pack="general")
            item = lambda name, **more: {"set": name, "type": "thing", "evidence": ["recalled | model | test"], **more}
            graphboard.edit_map(folder, [{"define_type": "thing"}, item("b"), item("c"), item("a", needs=["b", "c"])])
            (folder / "queries.yaml").write_text(
                'has: {type: noul, params: [x], sparql: "ASK { ?x mk:needs ?y }"}\n'
                'which: {type: choice, params: [x], sparql: "SELECT ?choice WHERE { ?x mk:needs ?choice }"}\n')
            ask = lambda x: answers.answer(folder, {"state": {"x": x} if x else {}, "questions": {
                "has": {"type": "noul", "instructions": "?"}, "other": {"type": "noul", "instructions": "?"},
                "which": {"type": "choice", "instructions": "?", "criteria": {"b": "", "c": "", "d": ""}}}})["answers"]
            self.assertEqual(ask("a")["has"]["noul"], 1.0)
            self.assertEqual(ask("a")["which"]["probabilities"], {"b": 0.5, "c": 0.5, "d": 0.0})
            self.assertEqual((ask("b")["has"]["noul"], "which" in ask("b"), ask(None)), (0.0, False, {}))
            # Facts sent with a request join the board for that call only.
            (folder / "queries.yaml").write_text(
                'ok: {type: noul, params: [order], sparql: "ASK { ?order mk:status \\"delivered\\" ; mk:user ?u . '
                '?me mk:type \\"identity\\" ; mk:user ?u . ?order mk:has item:a }"}\n')
            facts = {"nodes": [{"id": "#W1", "type": "order", "fields": {"status": "delivered", "user": "u1"}},
                               {"id": "me", "type": "identity", "fields": {"user": "u1"}}],
                     "edges": [{"source": "#W1", "relation": "has", "target": "a"}]}
            ok = lambda **state: answers.answer(folder, {"state": state, "questions": {"ok": {"type": "noul"}}})["answers"]
            self.assertEqual(ok(order="#W1", facts=facts)["ok"]["noul"], 1.0)
            self.assertEqual(ok(order="#W1")["ok"]["noul"], 0.0)
            with self.assertRaises(ValueError):
                ok(order="#W1", facts={"nodes": [{}]})
            # A query can say what must be known first: without it the question is left out, not answered no.
            (folder / "queries.yaml").write_text(
                'ok: {type: noul, params: [order], known: "ASK { ?order mk:status ?s }", '
                'sparql: "ASK { ?order mk:status \\"delivered\\" }"}\n')
            self.assertEqual((ok(order="#W1"), ok(order="#W1", facts=facts)["ok"]["noul"]), ({}, 1.0))


class EngineTest(unittest.TestCase):
    """The reference engine always; Postgres when GRAPHBOARD_PG holds a database's address."""

    def exercise(self, one, other):
        one.upsert_node("a", {"type": "fact"})
        one.upsert_node("a", {"title": "A"})
        self.assertEqual((one.get_node("a"), one.get_node("zz")), ({"type": "fact", "title": "A"}, None))
        for child, parent in (("door-red", "door"), ("door", "thing"), ("door-blue", "door")):
            one.upsert_edge(child, "parent", parent)
        one.upsert_edge("thing", "parent", "door-red")                   # a cycle ends
        self.assertEqual(one.ancestors("door-red", "parent"), [("door", 1), ("thing", 2)])
        self.assertEqual((one.ancestors("door-blue", "parent", 1), one.ancestors("door-red", "other")), ([("door", 1)], []))
        one.upsert_edge("a", "transition", "b", {"prior": 1})
        self.assertEqual((one.count("a", "transition", "b", "turn"), one.count("a", "transition", "b", "turn", 2)), (1, 3))
        self.assertEqual(one.neighbours("a"), [{"source": "a", "relation": "transition", "target": "b",
                                                "fields": {"prior": 1, "turn": 3}}])
        self.assertEqual((len(one.neighbours("b", back=True)), one.neighbours("b"), one.neighbours("a", "needs")), (1, [], []))
        one.put("a", "m/1", [1, 0])
        one.put("b", "m/1", [0, 1])
        self.assertEqual([i for i, _ in one.nearest("m/1", [0.9, 0.1], 2)], ["a", "b"])
        self.assertAlmostEqual(one.nearest("m/1", [1, 0], 1)[0][1], 1.0)
        with tempfile.TemporaryDirectory() as d:
            one.export(d)
            other.load(d)
        self.assertEqual(other.rows(), one.rows())

    def test_reference(self):
        import engine
        self.exercise(engine.Files(), engine.Files())

    @unittest.skipUnless(os.environ.get("GRAPHBOARD_PG"), "no database named in GRAPHBOARD_PG")
    def test_postgres(self):
        import engine, uuid
        url = os.environ["GRAPHBOARD_PG"]
        self.exercise(engine.Postgres(url, uuid.uuid4().hex), engine.Postgres(url, uuid.uuid4().hex))


class EngineWireTest(unittest.TestCase):
    """The engine's operations over HTTP (enginewire.py), on the reference engine: a caller that may not import graphboard."""

    def setUp(self):
        import enginewire
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        enginewire._open.clear()
        self.addCleanup(enginewire._open.clear)
        self.env = unittest.mock.patch.dict(os.environ)
        self.env.start()
        self.addCleanup(self.env.stop)
        os.environ.pop("GRAPHBOARD_PG", None)
        httpd = dashboard.server(self.tmp.name, 0)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        self.base = f"http://127.0.0.1:{httpd.server_address[1]}/engine/ledger/v1/"

    def call(self, op, body):
        request = urllib.request.Request(self.base + op, json.dumps(body).encode(), {"content-type": "application/json"})
        with urllib.request.urlopen(request) as r:
            return json.loads(r.read())["ok"]

    def test_operations_and_a_reopened_engine_keeps_what_was_written(self):
        import enginewire
        self.call("node", {"id": "cache:1", "data": {"answers": {"x": 1}, "source": "s2"}})
        self.assertEqual(self.call("get", {"id": "cache:1"}), {"answers": {"x": 1}, "source": "s2"})
        self.assertIsNone(self.call("get", {"id": "cache:none"}))
        edge = {"source": "situation:lookup", "relation": "tier", "target": "cache", "name": "right"}
        self.assertEqual((self.call("count", edge), self.call("count", {**edge, "by": 2})), (1, 3))
        self.assertEqual(self.call("neighbours", {"id": "situation:lookup"})[0]["fields"], {"right": 3})
        self.call("edge", {"source": "door-red", "relation": "parent", "target": "door"})
        self.assertEqual(self.call("ancestors", {"id": "door-red", "relation": "parent"}), [["door", 1]])
        self.call("vector", {"id": "a", "model": "m/1", "vector": [1, 0]})
        self.assertEqual(self.call("nearest", {"model": "m/1", "vector": [1, 0], "k": 1})[0][0], "a")
        enginewire._open.clear()                                     # a new process opens the files again
        self.assertEqual(self.call("get", {"id": "cache:1"})["source"], "s2")
        self.assertEqual(self.call("neighbours", {"id": "situation:lookup"})[0]["fields"], {"right": 3})

    def test_bad_requests_are_refused_and_nothing_runs_arbitrary_sql(self):
        for op, body in (("get", {}), ("count", {"source": "a", "relation": "r", "target": "t", "name": "n", "by": "x"}),
                         ("nearest", {"model": "m", "vector": [], "k": 1}), ("ancestors", {"id": "a", "relation": "r", "limit": 99}),
                         ("sql", {"query": "select 1"}), ("node", {"id": "a", "data": []})):
            with self.assertRaises(urllib.error.HTTPError, msg=op) as raised:
                self.call(op, body)
            self.assertEqual(raised.exception.code, 400)
        bad = urllib.request.Request(self.base.replace("/ledger/", "/..%2Fx/") + "get", b"{}", {})
        with self.assertRaises(urllib.error.HTTPError):
            urllib.request.urlopen(bad)


class OutsideSourceTest(unittest.TestCase):
    def test_a_source_is_cited_in_place_and_a_change_makes_the_claim_stale(self):
        import approval, sources
        with tempfile.TemporaryDirectory() as d:
            code = Path(d) / "code"
            code.mkdir()
            (code / "a.py").write_text('"""Does the thing."""\n')
            (code / ".env").write_text("TOKEN=1\n")
            folder = graphboard.new_client(Path(d) / "maps", "x", pack="general")
            info = yaml.safe_load((folder / "client.yaml").read_text())
            (folder / "client.yaml").write_text(yaml.safe_dump({**info, "sources": {"code": str(code)}, "approve": "auto"}))
            mark, lines = sources.look(folder)
            self.assertTrue(any("saved: added document" in l for l in lines), lines)
            self.assertFalse((folder / "material/a.py").exists())
            self.assertEqual(sources.look(folder, mark)[1], [])
            self.assertEqual(sources.look(folder)[1], [])          # a repeat changes nothing
            self.assertEqual(graphboard.verify(folder, "code:.env:L1", '"TOKEN=1"'), "missing")
            item = graphboard.build(folder)["items"][0]
            cite = item["evidence"][0]["source"]
            self.assertRegex(cite, r"^code:a.py:L1@[0-9a-f]{12}$")
            # A claim about it, then the line changes: the encoder renews its own, the other stays and is stale.
            approval.submit(folder, [{"set": "claim", "type": "document", "evidence": ['stated | code:a.py:L1 | "the thing"']}])
            before = graphboard.stamp(folder)
            (code / "a.py").write_text('"""Does another thing."""\n')
            self.assertNotEqual(graphboard.stamp(folder), before)
            _, lines = sources.look(folder, mark)
            self.assertTrue(any(l.startswith("stale: claim cites") for l in lines), lines)
            self.assertEqual([i for i, _ in sources.stale_claims(folder)], ["claim"])
            self.assertEqual(graphboard.build(folder)["problems"], [])
            # A new claim cannot bring in a fingerprint that does not match.
            self.assertTrue(graphboard.edit_map(folder, [{"set": "claim", "add_evidence": [f'stated | {cite} | "made up"']}])[1])


class AppearanceTest(unittest.TestCase):
    def test_a_lookup_that_makes_a_fact_known_is_counted(self):
        import modules, approval, graph
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "w", pack="experience")
            (folder / "material/traces").mkdir(parents=True)
            for e in range(8):
                seen = [{"user": "u"}, {"user": "u", "status": "pending"}, {"user": "u", "status": "pending"}]
                steps = [{"index": i, "verdict": "run", "action": "look", "state": {"observation": o}} for i, o in enumerate(seen)]
                (folder / f"material/traces/ep{e}.json").write_text(json.dumps({"steps": steps}))
            modules.run(folder, "traces")
            modules.run(folder, "learn")
            approval.decide(folder, "all", True)
            found = [x["fields"]["changes"]["look"]["absent"] for x in graph.load(folder)[2] if x["relation"] == "transition"]
            self.assertEqual(found, [{'absent -> "pending"': 7}])


class SealingTest(unittest.TestCase):
    def test_a_sealed_graph_holds_and_takes_no_evaluation_names(self):
        import answers, graph
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "x", pack="general")
            item = {"set": "a", "type": "thing", "reward": 1, "return_policy": "30 days", "evidence": ["recalled | model | t"]}
            graphboard.edit_map(folder, [{"define_type": "thing"}, item])
            self.assertEqual(len(graph.export(folder)), 3)
            with (folder / "client.yaml").open("a") as f:
                f.write("sealed: true\n")
            self.assertEqual([p for p in graphboard.build(folder)["problems"] if "sealed" in p],
                             ["a: sealed, and reward names evaluation material"])
            self.assertEqual(graph.export(folder), [])
            self.assertFalse((folder / "graph/nodes.jsonl").exists())
            with self.assertRaises(ValueError):
                graph.query(folder, "ASK { ?s ?p ?o }")
            self.assertEqual(graphboard.edit_map(folder, [{"set": "a", "reward": None}])[1], [])
            self.assertTrue(graphboard.edit_map(folder, [{"set": "a", "Gold-Label": "x"}])[1])
            for state in ({"gold": 1}, {"facts": {"nodes": [{"id": "n", "fields": {"success": True}}]}},
                          {"facts": {"edges": [{"source": "n", "relation": "reward", "target": "a"}]}}):
                with self.assertRaises(ValueError):
                    answers.answer(folder, {"state": state, "questions": {}})


class OldFolderTest(unittest.TestCase):
    def test_a_folder_made_before_the_rename_keeps_its_file(self):
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "x", pack="general")
            (folder / "map.yaml").write_text("items: {}\n")
            graphboard.edit_map(folder, [{"define_type": "thing"}, {"set": "a", "type": "thing", "evidence": ["recalled | model | t"]}])
            self.assertEqual([i["id"] for i in graphboard.build(folder)["items"]], ["a"])
            self.assertFalse((folder / "board.yaml").exists())


class ExperienceTest(unittest.TestCase):
    """A made-up world: a thing seen at (right, forward), turning, and picking up a named item."""

    def setUp(self):
        import json
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(self.tmp.name, "w", pack="experience")
        traces = self.folder / "material/traces"
        traces.mkdir(parents=True)
        for e in range(10):
            r, f, bag, steps = e % 4 - 1, e % 3 + 1, [], []
            seen = lambda: {"summary": "x" * 80, "objects": [{"type": "key", "right": r, "forward": f}], "bag": list(bag), "light": "off"}
            for i, (action, params) in enumerate([("turn", {}), ("take", {"item": f"nut{e}"}), ("turn", {}), ("wait", {}),
                                                   ("turn", {}), ("take", {"item": "cog"})]):
                steps.append({"index": i, "verdict": "run", "action": action, "params": params, "state": {"observation": seen()}})
                if action == "turn":
                    r, f = f, -r
                elif action == "take":
                    bag.append(params["item"])
            steps.append({"index": 6, "verdict": "finish", "state": {"observation": seen()}})
            (traces / f"ep{e}.json").write_text(json.dumps({"steps": steps}))

    def test_rules_are_learned_from_episodes_and_scored_on_held_back_ones(self):
        import approval, modules
        modules.run(self.folder, "traces")
        self.assertIn("act-turn", {i["id"] for i in graphboard.build(self.folder)["items"]})
        modules.run(self.folder, "learn")
        self.assertEqual([i for i in graphboard.build(self.folder)["items"] if i["type"] == "rule"], [])
        self.assertTrue((self.folder / ".graphboard/queue.json").is_file())
        approval.decide(self.folder, "all", True)
        data = graphboard.build(self.folder)
        titles = [i["title"] for i in data["items"] if i["type"] == "rule"]
        self.assertEqual(data["problems"], [])
        for wanted in ("turn: objects.forward takes minus right", "turn: objects.right takes forward", "take: bag gains its item"):
            self.assertIn(wanted, titles)
        score = modules.run(self.folder, "score")
        self.assertRegex(score, r"changes foreseen +rules (\d+)/\1 ")
        self.assertIn("nothing changes 0/", score)
        self.assertNotIn("waiting", modules.run(self.folder, "learn"))
        import graph
        edges = graph.load(self.folder)[2]
        counted = [e["fields"]["counts"] for e in edges if e["relation"] == "transition"]
        self.assertTrue(any("turn" in c for c in counted))
        self.assertTrue(any("gains its item" in under for c in counted for under in c.get("take", {}).values()))
        light = [e["fields"] for e in edges if e["relation"] == "transition"]
        for fields in light:           # every labelled outcome has its typed one
            total = lambda part: sum(n for by in fields[part].values() for under in by.values() for n in under.values())
            self.assertEqual(total("counts"), total("changes"))
        self.assertTrue(any(" -> " in move for f in light for by in f["changes"].values() for u in by.values() for move in u))


class McpHttpTest(unittest.TestCase):
    def test_http_flag_parses_and_the_streamable_app_answers_initialize(self):
        import mcp_server
        from starlette.testclient import TestClient
        self.assertEqual(mcp_server.parse_args(["f"]), ("f", None, "agent"))
        self.assertEqual(mcp_server.parse_args(["f", "--http", "8801"]), ("f", ("127.0.0.1", 8801), "agent"))
        self.assertEqual(mcp_server.parse_args(["f", "--http", "0.0.0.0:9", "--actor", "planner"]), ("f", ("0.0.0.0", 9), "planner"))
        for bad in (["f", "--http", "nope"], ["f", "--actor"], ["f", "--actor", "--http"]):
            with self.assertRaises(SystemExit):
                mcp_server.parse_args(bad)
        app = mcp_server.server(HERE / "examples/gears").streamable_http_app()
        hdr = {"accept": "application/json, text/event-stream", "content-type": "application/json"}
        body = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "t", "version": "0"}}}
        with TestClient(app, base_url="http://127.0.0.1:8801") as c:
            r = c.post("/mcp", json=body, headers=hdr)
        self.assertEqual(r.status_code, 200)
        self.assertIn("graphboard", r.text)

    def test_the_board_view_is_declared_and_served(self):
        import mcp_server
        from starlette.testclient import TestClient
        app = mcp_server.server(HERE / "examples/gears").streamable_http_app()
        hdr = {"accept": "application/json, text/event-stream", "content-type": "application/json"}
        with TestClient(app, base_url="http://127.0.0.1:8801") as c:
            r = c.post("/mcp", headers=hdr, json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
                "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "t", "version": "0"}}})
            hdr = {**hdr, "mcp-session-id": r.headers["mcp-session-id"], "mcp-protocol-version": "2025-03-26"}
            c.post("/mcp", headers=hdr, json={"jsonrpc": "2.0", "method": "notifications/initialized"})
            def ask(i, method, params=None):
                got = c.post("/mcp", headers=hdr, json={"jsonrpc": "2.0", "id": i, "method": method, "params": params or {}})
                return json.loads(next(l[5:] for l in got.text.splitlines() if l.startswith("data:")))["result"]
            listed = ask(2, "resources/list")["resources"]
            view = next(x for x in listed if x["uri"] == "ui://graphboard/board")
            self.assertEqual(view["mimeType"], "text/html;profile=mcp-app")
            html = ask(3, "resources/read", {"uri": "ui://graphboard/board"})["contents"][0]
            self.assertEqual(html["mimeType"], "text/html;profile=mcp-app")
            self.assertIn("ui/initialize", html["text"])
            self.assertNotIn("http://", html["text"].replace("http://www.w3.org/2000/svg", ""))
            tools = {t["name"]: t for t in ask(4, "tools/list")["tools"]}
            self.assertEqual(tools["graph_view"]["_meta"]["ui"]["resourceUri"], "ui://graphboard/board")
            self.assertNotIn("ui", tools["context"].get("_meta") or {})
            shown = json.loads(ask(5, "tools/call", {"name": "graph_view", "arguments": {"limit": 3}})["content"][0]["text"])
            self.assertEqual(len(shown["nodes"]), 3)
            self.assertTrue(shown["truncated"])
            self.assertTrue(all(e["source"] in {n["id"] for n in shown["nodes"]} for e in shown["edges"]))
            full = json.loads(ask(6, "tools/call", {"name": "graph_view", "arguments": {}})["content"][0]["text"])
            self.assertTrue(full["edges"] and not full["truncated"] and full["nodes"][0]["color"])


class ToolsOverMcpTest(unittest.TestCase):
    """What a model would call, called without one."""

    def test_the_core_answers_over_mcp(self):
        from mcp import Client
        import mcp_server

        async def run():
            async with Client(mcp_server.server(HERE / "examples/gears")) as client:
                async def call(tool, **args):
                    result = await client.call_tool(tool, args)
                    self.assertFalse(result.is_error, result.content[0].text)
                    return result.content[0].text
                return (await call("candidates", slot="driven-gear"), await call("connections"),
                        await call("rollup", item="pinion"), await call("pack_tools"), await call("impact", item="pinion"))
        options, joined, branch, offered, hit = asyncio.run(run())
        self.assertIn("FITS    gear-a", options)
        self.assertIn("FITS    mesh", joined)
        self.assertIn("pinion-teeth", branch)
        self.assertIn("lists no tools", offered)
        self.assertIn("mesh", hit)


class ParameterTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(self.tmp.name, "x", pack="general")
        item = lambda name, type_, **more: {"set": name, "type": type_, "evidence": ["recalled | model | test"], **more}
        self.assertEqual(graphboard.edit_map(self.folder, [
            item("motor", "option"), item("speed", "parameter", paramOf="motor", default=100, min=10, max=200),
            item("load", "option", derive={"power": "@speed.value * 2"})])[1], [])

    def items(self):
        return {i["id"]: i for i in graphboard.build(self.folder)["items"]}

    def test_a_knob_has_a_default_a_range_and_feeds_what_derives_from_it(self):
        self.assertEqual((self.items()["speed"]["knob"]["verdict"], self.items()["load"]["values"]["power"]), ("fits", 200))
        graphboard.edit_map(self.folder, [{"set": "speed", "value": 500}])
        self.assertTrue(any("over the max" in text for _, text in graphboard.build(self.folder)["gaps"]))

    def test_the_screen_tunes_a_knob_within_its_range_and_cites_the_choice(self):
        import cms
        with self.assertRaises(ValueError):
            cms.act(self.folder, {"do": "tune", "item": "speed", "value": "5000"})
        cms.act(self.folder, {"do": "tune", "item": "speed", "value": "150"})
        speed = self.items()["speed"]
        self.assertEqual((speed["values"]["value"], speed["proof"]["value"]["status"], self.items()["load"]["values"]["power"]), (150, "found", 300))
        cms.act(self.folder, {"do": "tune", "item": "speed", "value": ""})
        self.assertNotIn("value", self.items()["speed"]["values"])
        self.assertEqual(graphboard.build(self.folder)["problems"], [])

    def test_every_runtime_entry_still_points_at_a_line_in_the_code(self):
        for entry in yaml.safe_load((HERE / "selfruntime.yaml").read_text()):
            if "code" in entry:
                self.assertIn(entry["code"][1], (HERE / entry["code"][0]).read_text(), entry["id"])

    def test_the_self_map_names_processes_slots_and_knobs_and_keeps_a_users_choice(self):
        import cms, selfmap
        own = Path(self.tmp.name) / "self"
        help_text = "Claude Code - starts an interactive session by default\n  --model <model>  x\n  (low, medium, high, xhigh, max)\n"
        selfmap.refresh(own, help_text=help_text)
        data = cms.data(own)
        found = {i["id"]: i for i in data["items"]}
        self.assertEqual(data["problems"], [])
        self.assertTrue({"dashboard", "map-server", "claude-model", "claude-effort", "approve-setting", "skill-graph"} <= set(found))
        self.assertNotIn("claude-plugins", found)          # nothing said it: left out
        self.assertEqual({o["id"] for o in data["slots"]["claude-model"]}, {"model-haiku", "model-sonnet", "model-opus"})
        cms.act(own, {"do": "tune", "item": "claude-effort", "value": "low"})
        selfmap.refresh(own, help_text=help_text)
        effort = {i["id"]: i for i in graphboard.build(own)["items"]}["claude-effort"]
        self.assertEqual((effort["values"]["value"], effort["proof"]["value"]["status"]), ("low", "found"))


class DesignModuleTest(unittest.TestCase):
    """Slots, parameters and connections are a module: a plain board has none of it until it speaks its words."""
    WORDS = ({"parameter", "slot", "option", "catalog", "port", "connection"}, {"paramOf", "fills", "listedIn", "portOf", "joins"})

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(self.tmp.name, "plain", pack="general")
        self.line = "recalled | model | test"
        graphboard.edit_map(self.folder, [{"define_type": "thing"}, {"set": "box", "type": "thing", "colour": "red", "evidence": [self.line]}])

    def assert_plain(self, data):
        self.assertEqual(data["modules"], [])
        self.assertFalse(self.WORDS[0] & set(data["style"]["types"]))
        self.assertFalse(self.WORDS[1] & set(data["style"]["relations"]))

    def offered(self, folder, *calls):
        """(tool names, the edit tool's description) at the start, each call's reply, then the tool names after."""
        from mcp import Client
        import mcp_server

        async def run():
            async with Client(mcp_server.server(folder)) as client:
                listed = lambda: client.list_tools(cache_mode="bypass")
                first = (await listed()).tools
                replies = []
                for name, args in calls:
                    result = await client.call_tool(name, args)
                    replies.append(result.content[0].text)
                return {t.name for t in first}, next(t for t in first if t.name == "edit"), replies, {t.name for t in (await listed()).tools}
        return asyncio.run(run())

    def test_a_plain_map_has_none_of_the_machinery(self):
        import chat, cms
        data = graphboard.build(self.folder)
        self.assert_plain(data)
        self.assertFalse({"values", "requires", "derive", "proof", "written"} & set(data["items"][0]))
        screen = cms.data(self.folder)
        self.assertNotIn("slots", screen)
        self.assertFalse(self.WORDS[0] & set(screen["types"]))
        with self.assertRaises(ValueError):
            cms.act(self.folder, {"do": "tune", "item": "box", "value": "1"})
        tools, edit, (overview,), _ = self.offered(self.folder, ("overview", {}))
        self.assertFalse({"candidates", "connections"} & tools)
        self.assertIn("rollup", tools)
        self.assertNotIn("requires", edit.description)
        self.assertEqual(sorted(edit.input_schema["properties"]), ["based_on", "changes", "dry_run"])
        self.assertFalse(any(w in overview for w in ("paramOf", "portOf", "connection =")))
        about = chat.command(self.folder, "claude", "hi", "haiku")[0][-1]
        self.assertNotIn("# The design module", about)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(graphboard.main(["connections", str(self.folder)]), 0)
        self.assertIn("nothing in this board joins ports", out.getvalue())
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(graphboard.main(["candidates", str(self.folder), "box"]), 1)
        self.assertIn("requires nothing yet", err.getvalue())

    def test_a_map_takes_the_module_on_by_speaking_its_words(self):
        import chat
        note = graphboard.save_note(self.folder, "The box needs a lid.").relative_to(self.folder).as_posix()
        slot = {"set": "lid", "type": "slot", "evidence": [f'stated | {note}:L3 | "needs a lid"']}
        waits = {**slot, "evidence": [self.line]}              # what waits for the user takes nothing on yet
        tools, _, (queued, reply), after = self.offered(self.folder, ("edit", {"changes": [waits]}),
                                                        ("edit", {"changes": [{**slot, "set": "rim"}]}))
        self.assertNotIn("candidates", tools)
        self.assertIn("waiting for the user", queued)
        self.assertNotIn("# The design module", queued)
        self.assertIn("saved: added slot rim", reply)
        self.assertIn("# The design module", reply)
        self.assertTrue({"candidates", "connections"} <= after)
        self.assertEqual(graphboard.build(self.folder)["modules"], ["design"])
        tools, edit, _, _ = self.offered(self.folder)           # a server started afterwards offers it from the first
        self.assertIn("candidates", tools)
        self.assertIn("requires", edit.description)
        self.assertIn("# The design module", chat.command(self.folder, "claude", "hi", "haiku")[0][-1])
        self.assertEqual(graphboard.edit_map(self.folder, [{"drop": "rim"}])[1], [])
        self.assert_plain(graphboard.build(self.folder))
        # A relation or a field alone is enough; the module's names stay taken, as they were.
        for change in ({"set": "box", "joins": "box"}, {"set": "box", "derive": {"two": "1 + 1"}}):
            self.assertEqual(graphboard.edit_map(self.folder, [change], dry_run=True)[2]["modules"], ["design"], change)
        for taken in ({"define_type": "port"}, {"define_relation": "joins"}):
            self.assertTrue(any("already defines" in p for p in graphboard.edit_map(self.folder, [taken])[1]), taken)

    def test_a_pack_or_a_map_opts_in_and_a_packs_own_word_does_not(self):
        info = self.folder / "client.yaml"
        info.write_text("pack: general\nmodules: [design]\n")
        self.assertIn("slot", graphboard.build(self.folder)["style"]["types"])
        info.write_text("pack: general\nmodules: [nothing]\n")
        self.assertTrue(any("no module" in p for p in graphboard.build(self.folder)["problems"]))
        self.assertIn("fills", graphboard.load_pack("software")["relations"])
        self.assertEqual(graphboard.load_pack("software")["modules"], ("design",))
        business = graphboard.build(EXAMPLE)                        # it has a fills relation of its own
        self.assertEqual((business["modules"], business["problems"]), ([], []))
        self.assertTrue(any("fills" in i["rel"] for i in business["items"]))
        for folder in (HERE / "examples/gears", HERE / "catalogs/seed"):
            self.assertEqual(graphboard.build(folder)["modules"], ["design"], folder)

    def test_the_screen_serves_the_modules_part(self):
        import cms
        httpd = dashboard.server(self.tmp.name, 0)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        base = f"http://127.0.0.1:{httpd.server_address[1]}/c/{self.folder.name}"
        with urllib.request.urlopen(base + "/module/design.js") as r:
            self.assertEqual(r.headers.get_content_type(), "text/javascript")
            self.assertIn("MODULES.design", r.read().decode())
        for other in ("/module/software.js", "/module/..%2F..%2Fvendor.js"):
            with self.assertRaises(urllib.error.HTTPError):
                urllib.request.urlopen(base + other)
        self.assertNotIn("knobControl(i.", (HERE / "cms.html").read_text())
        self.assertEqual(cms.data(HERE / "examples/gears")["slots"].keys(), {"driven-gear"})


def graph_context(folder, name):
    import graph
    return graph.context(folder, name)


class LocalInstanceTest(unittest.TestCase):
    def setUp(self):
        import local
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "mind-root"
        self.folder = local.create(self.root, "lmstudio/tiny")
        self.cfg = local.config(self.root)

    def test_a_new_instance_is_blank(self):
        self.assertEqual((graphboard.build(self.folder)["items"], graphboard.build(self.folder)["problems"]), ([], []))
        self.assertIsNone(__import__("local").config(Path(self.tmp.name)))

    def test_no_login_or_foreign_setting_reaches_a_local_model(self):
        import local
        env = local.environment(self.root, self.cfg, {"PATH": "p", "ANTHROPIC_API_KEY": "real", "CLAUDE_CODE_OAUTH_TOKEN": "real",
                                                       "CLAUDECODE": "1", "AWS_BEARER_TOKEN_BEDROCK": "real"})
        self.assertNotIn("real", env.values())
        self.assertEqual((env["ANTHROPIC_AUTH_TOKEN"], env["ANTHROPIC_DEFAULT_HAIKU_MODEL"], env["PATH"]), ("graphboard-local", "lmstudio/tiny", "p"))
        self.assertTrue(env["CLAUDE_CONFIG_DIR"].startswith(str(self.root.resolve())))
        args = local.chat_command(self.folder, "claude", "hello", self.cfg)
        self.assertEqual(args[args.index("--tools") + 1], "")
        self.assertIn("--system-prompt", args)

    def test_a_small_model_may_take_the_background_slot_only(self):
        import local
        env = local.environment(self.root, {**self.cfg, "small": "gw/mini"}, {"PATH": "p"})
        self.assertEqual((env["ANTHROPIC_DEFAULT_HAIKU_MODEL"], env["ANTHROPIC_DEFAULT_SONNET_MODEL"], env["ANTHROPIC_DEFAULT_OPUS_MODEL"],
                          env["ANTHROPIC_MODEL"]), ("gw/mini", "lmstudio/tiny", "lmstudio/tiny", "lmstudio/tiny"))

    def test_small_models_get_ready_evidence_and_a_bare_line_reference_waits(self):
        import approval, local
        note = graphboard.save_note(self.folder, "My workshop has a laser.", "the user").relative_to(self.folder).as_posix()
        sent = local.prompt(self.folder, "My workshop has a laser.", note)
        self.assertIn(f'stated | {note}:L3 | "My workshop has a laser."', sent)
        out = approval.submit(self.folder, [{"set": "laser", "type": "option", "evidence": [f"stated | {note}:L3"]}])
        self.assertIn("waiting", out[0])
        self.assertIn("My workshop has a laser.", approval.queue(self.folder)[0]["change"]["evidence"][0])
        refused = approval.submit(self.folder, [{"set": "saw", "type": "option"}])
        self.assertIn("evidence is written", " ".join(refused))
        self.assertFalse(graphboard.web_allowed(self.folder))

    def test_items_may_wait_on_a_waiting_type_and_nothing_queues_twice(self):
        import approval
        note = graphboard.save_note(self.folder, "My workshop has a laser.", "the user").relative_to(self.folder).as_posix()
        define = {"define_type": "machine", "note": "does work"}
        item = {"set": "laser", "type": "machine", "evidence": [f'stated | {note}:L3 | "has a laser"']}
        approval.submit(self.folder, [dict(define)])
        self.assertIn("waiting", " ".join(approval.submit(self.folder, [dict(item)])))
        self.assertIn("already waiting", approval.submit(self.folder, [dict(define)])[0])
        self.assertEqual(len(approval.queue(self.folder)), 2)
        self.assertEqual(approval.decide(self.folder, "all", True), 2)
        self.assertEqual([i["id"] for i in graphboard.build(self.folder)["items"]], ["laser"])

    def test_memory_comes_with_each_message_and_circles_are_cut(self):
        import chat, local
        note = graphboard.save_note(self.folder, "hi", "the user").relative_to(self.folder).as_posix()
        sent = local.prompt(self.folder, "hi", note, [{"who": "you", "text": "my name is Sam"}])
        self.assertIn("them: my name is Sam", sent)
        self.assertIn("Items on the board (0)", sent)
        self.assertIn("mcp__graphboard__overview", local.chat_command(self.folder, "claude", sent, self.cfg))
        talk = chat.Chat(self.folder)
        stopped = []

        class Running:
            def poll(self): return None
            def terminate(self): stopped.append(True)
        for _ in range(3):
            talk.watch(Running(), "same call")
        self.assertEqual(len(stopped), 1)

    def test_history_stays_on_the_item_and_adds_nothing(self):
        import graph
        line = ["recalled | model | a test"]
        graphboard.edit_map(self.folder, [{"define_type": "tool"}, {"set": "shop", "type": "tool", "evidence": line},
                                      {"set": "shed", "type": "tool", "evidence": line},
                                      {"set": "saw", "type": "tool", "partOf": "shop", "colour": "red", "status": "ok", "evidence": line}])
        def change(**k):
            self.assertEqual(graphboard.edit_map(self.folder, [{"set": "saw", **k}])[1], [])
            return {i["id"]: i for i in graphboard.build(self.folder)["items"]}
        change(status="broken")
        items = change(status="ok")                              # the same fact in two separate periods stays two
        self.assertEqual(len(items), 3)                          # history never adds items
        saw = items["saw"]
        self.assertEqual([w["value"] for w in saw["was"]], ["ok", "broken"])
        self.assertEqual(saw["fields"]["status"], "ok")          # the current value stays plain
        self.assertEqual((saw["fields"]["colour"], saw["rel"]["partOf"]), ("red", ["shop"]))   # nothing else retired
        self.assertNotIn("was", saw["fields"])
        saw = change(partOf="shed", as_of="2026-01-02")["saw"]
        self.assertEqual((saw["was"][-1]["property"], saw["was"][-1]["value"], saw["was"][-1]["until"]), ("partOf", "shop", "2026-01-02"))
        before = (self.folder / "board.yaml").read_text()
        _, problems, _ = graphboard.edit_map(self.folder, [{"set": "saw", "status": "gone"}, {"set": "x", "type": "tool", "partOf": "nowhere"}])
        self.assertTrue(problems)                                # many changes at once pass the same checks
        self.assertEqual((self.folder / "board.yaml").read_text(), before)
        with self.assertRaises(ValueError):
            graphboard.edit_map(self.folder, [{"set": "saw", "was": []}])
        self.assertIn("was (status", graph.context(self.folder, "saw"))
        change(status="x", colour="blue", add_evidence=line)
        self.assertNotIn("&id", (self.folder / "board.yaml").read_text())      # a file people can read

    def test_links_add_up_and_instead_ends_one(self):
        import approval
        line = ["recalled | model | a test"]
        graphboard.edit_map(self.folder, [{"define_type": "thing"}, {"define_relation": "ownedBy"},
                                      *[{"set": n, "type": "thing", "evidence": line} for n in ("a", "b", "bike", "priya", "marta")]])
        say = lambda **k: approval.remember(self.folder, "bike", "thing", line[0], **k)
        with unittest.mock.patch.object(approval, "mode", lambda folder: "auto"):
            say(needs="a"); say(needs="b"); say(link="ownedBy", to="priya")
            say(link="ownedBy", to="marta", instead="priya")
        bike = next(i for i in graphboard.build(self.folder)["items"] if i["id"] == "bike")
        self.assertEqual((bike["rel"]["needs"], bike["rel"]["ownedBy"]), (["a", "b"], ["marta"]))
        self.assertEqual([(w["property"], w["value"]) for w in bike["was"]], [("ownedBy", "priya")])
        self.assertIn("no ownedBy link", approval.remember(self.folder, "bike", "thing", line[0], link="ownedBy", to="a", instead="b")[0])

    def test_the_store_can_be_swapped(self):
        import approval, ledger, storage
        held = {}

        class Memory:
            def __init__(self, folder):
                self.it = held.setdefault(str(Path(folder).resolve()), {"map": None, "queue": [], "writes": 0, "undo": []})
            def read(self): return self.it["map"]
            def write(self, text): self.it.update(map=text, writes=self.it["writes"] + 1)
            def mark(self): return f"-{self.it['writes']}"
            def queue(self): return json.loads(json.dumps(self.it["queue"]))
            def keep_queue(self, entries): self.it["queue"] = json.loads(json.dumps(entries, default=str))
            def keep_undo(self, record): self.it["undo"].append(record)
            def last_undo(self): return (len(self.it["undo"]) - 1, self.it["undo"][-1]) if self.it["undo"] else None
            def drop_undo(self, key): del self.it["undo"][key]

        config = self.folder.parent / "graphboard.yaml"
        with unittest.mock.patch.dict(storage.KINDS, {"memory": Memory}):
            config.write_text(config.read_text() + "store: memory\n")
            line = "recalled | model | a test"
            before = graphboard.stamp(self.folder)
            approval.submit(self.folder, [{"define_type": "tool"}, {"set": "saw", "type": "tool", "evidence": [line]}], setting="review")
            self.assertEqual((len(approval.queue(self.folder)), graphboard.build(self.folder)["items"]), (2, []))
            approval.decide(self.folder, "all", True)
            approval.submit(self.folder, [{"set": "saw", "colour": "red"}], setting="auto")
            approval.submit(self.folder, [{"rename": "saw", "to": "bandsaw"}], setting="auto")
            self.assertEqual([i["id"] for i in graphboard.build(self.folder)["items"]], ["bandsaw"])
            approval.undo(self.folder)
            self.assertEqual([i["id"] for i in graphboard.build(self.folder)["items"]], ["saw"])
            self.assertNotEqual(graphboard.stamp(self.folder), before)
            self.assertIn("saw", graph_context(self.folder, "saw"))
            self.assertFalse((self.folder / "board.yaml").exists())               # nothing went round the store
            self.assertFalse((self.folder / ".graphboard" / "queue.json").exists())
            # The ledger is files whatever the store, and replays onto a board in the same kind of store.
            self.assertEqual([r["activity"] for r in ledger.lines(self.folder)][-4:], ["approve", "edit", "edit", "undo"])
            self.assertEqual(ledger.replay(self.folder), storage.of(self.folder).read())
        with self.assertRaises(ValueError):
            graphboard.build(self.folder)               # a store that is not there is said, not quietly replaced

    def test_a_question_cannot_carry_a_change_past_approval(self):
        import approval
        line = ["recalled | model | a test"]
        graphboard.edit_map(self.folder, [{"define_type": "thing"}, {"set": "a", "type": "thing", "evidence": line}])
        for change in ({"ask": "why?", "drop": "a"}, {"ask": "why?", "set": "a", "colour": "red"}):
            out = " ".join(approval.submit(self.folder, [change], setting="add"))
            self.assertIn("one thing a change", out)
        self.assertEqual([i["id"] for i in graphboard.build(self.folder)["items"]], ["a"])
        self.assertNotIn("colour", graphboard.build(self.folder)["items"][0]["fields"])

    def test_a_held_item_stays_held_when_sent_again(self):
        import approval, same
        note = graphboard.save_note(self.folder, "I have a cutter.", "the user").relative_to(self.folder).as_posix()
        quoted = f'stated | {note}:L3 | "I have a cutter."'
        with unittest.mock.patch.object(approval, "mode", lambda folder: "auto"):
            approval.remember(self.folder, "laser-cutter", "machine", "recalled | model | x")
            config = self.folder.parent / "graphboard.yaml"
            config.write_text(config.read_text() + "same: {decider: 'http://127.0.0.1:9'}\n")
            with unittest.mock.patch.object(same, "ask", lambda url, state: (0.5, "stub")):
                self.assertIn("may be the same", " ".join(approval.remember(self.folder, "cutter", "machine", "recalled | model | y")))
            out = " ".join(approval.remember(self.folder, "cutter", "machine", quoted))
            self.assertIn("may be the same", out)
            approval.submit(self.folder, [{"set": "cutter", "type": "machine", "evidence": [quoted], "colour": "red"}], setting="auto")
        self.assertEqual([i["id"] for i in graphboard.build(self.folder)["items"]], ["laser-cutter"])

    def test_same_or_new_ignores_a_proxy(self):
        import same, urllib.request
        used = []
        with unittest.mock.patch.object(urllib.request.OpenerDirector, "open",
                                        lambda opener, *a, **k: used.append(opener) or (_ for _ in ()).throw(OSError("stop"))):
            with unittest.mock.patch.dict(os.environ, {"http_proxy": "http://proxy.example.com:1"}):
                with self.assertRaises(OSError):
                    same.ask("http://127.0.0.1:9", {})
        self.assertFalse(any(isinstance(h, urllib.request.ProxyHandler) and h.proxies for h in used[0].handlers))

    def test_same_or_new_is_a_module_that_only_asks_when_turned_on(self):
        import approval, same
        line = 'recalled | model | the laser'
        def say(name, p, **k):
            asked = []
            def answer(url, state):
                asked.append(state["words"])
                if p is None:
                    raise OSError("nobody there")
                return p, "stub"
            with unittest.mock.patch.object(same, "ask", answer):
                return " ".join(approval.remember(self.folder, name, "machine", line, **k)), asked
        with unittest.mock.patch.object(approval, "mode", lambda folder: "auto"):
            say("laser-cutter", 0.99)
            out, asked = say("drill", 0.99)
            self.assertEqual(asked, [])                                  # off: nothing is asked
            config = self.folder.parent / "graphboard.yaml"
            config.write_text(config.read_text() + "same: {decider: 'http://127.0.0.1:9'}\n")
            self.assertIn("saved", say("lathe", 0.01)[0])                # surely new
            out = say("the-laser", 0.97)[0]
            self.assertIn("send name=", out.lower())                     # surely the same: add to that one
            self.assertEqual(approval.queue(self.folder), [])
            self.assertIn("may be the same", say("the-laser", 0.97)[0])   # insisted: the user decides
            self.assertIn("may be the same", say("cutter", 0.5)[0])       # unsure: waits even under auto
            self.assertEqual(len(approval.queue(self.folder)), 2)
            self.assertTrue(all("may be the same" in e["why"] for e in approval.queue(self.folder)))
            out = say("saw", None)[0]
            self.assertIn("not checked", out)
            self.assertIn("saved", out)
            self.assertEqual(len(same.record(self.folder).read_text().splitlines()), 4)
            config.write_text("same: {decider: 'http://decider.example.com'}\n")
            with self.assertRaises(ValueError):
                approval.remember(self.folder, "axe", "machine", line)

    def test_remember_keeps_types_and_links_clean(self):
        import approval
        import local
        line = 'recalled | model | a test'
        say = lambda *a, **k: " ".join(approval.remember(self.folder, *a, **k))
        say("priya", "person", line)
        self.assertIn("machinery", say("watts", "parameter", line))
        self.assertIn("there is person", say("sam", "persons", line))
        self.assertIn("both", say("hive", "beehive", line, link="ownedBy"))
        out = say("hive", "beehive", line, link="ownedBy", to="priya")
        self.assertNotIn("nothing written", out)
        waiting = [e["change"] for e in approval.queue(self.folder)]
        self.assertTrue(any(c.get("define_relation") == "ownedBy" for c in waiting) or
                        "ownedBy" in graphboard.build(self.folder)["style"]["relations"])
        self.assertIn("there is ownedBy", say("box", "thing", line, link="owned-by", to="priya"))
        types, links, _ = graphboard.everyday(graphboard.build(self.folder))
        self.assertNotIn("parameter", types)
        self.assertNotIn("joins", links)
        self.assertNotIn("parameter", local.memory(self.folder).split("Items in")[0])

    def test_remember_is_one_flat_call_per_thing(self):
        import approval
        note = graphboard.save_note(self.folder, "My workshop has a laser.", "the user").relative_to(self.folder).as_posix()
        line = f'stated | {note}:L3 | "My workshop has a laser."'
        self.assertIn("waiting", " ".join(approval.remember(self.folder, "Workshop", "place", line)))
        self.assertIn("waiting", " ".join(approval.remember(self.folder, "laser", "machine", line, part_of="workshop")))
        self.assertIn("remember it first", approval.remember(self.folder, "x", "machine", line, part_of="nowhere")[0])
        approval.decide(self.folder, "all", True)
        self.assertIn("saved", approval.remember(self.folder, "laser", "machine", line, prop="watts", value="40")[0])
        laser = next(i for i in graphboard.build(self.folder)["items"] if i["id"] == "laser")
        self.assertEqual((laser["rel"]["partOf"], laser["fields"]["watts"]), (["workshop"], "40"))

    def test_the_check_wants_a_tool_call_and_the_gateway_stays_on_this_machine(self):
        import local, subprocess
        self.assertIn("can call tools", local.check(self.root, send=lambda: {"content": [{"type": "tool_use"}]}))
        with self.assertRaises(ValueError):
            local.check(self.root, send=lambda: {"content": [{"type": "text", "text": "hello"}]})
        ran = []
        local.gateway(self.root, run=lambda args, **k: ran.append(args) or subprocess.CompletedProcess(args, 0, "", ""))
        self.assertIn("APP_HOST=127.0.0.1", ran[0])
        self.assertEqual(ran[0][ran[0].index("--pull") + 1], "never")

    def test_one_gateway_takes_other_providers_by_name_and_writes_no_key_down(self):
        import local, providers, subprocess
        env = self.root / ".env"
        env.write_text("export OPENROUTER_API_KEY='secret-one'\nCLAUDE_CODE_OAUTH_TOKEN=secret-two\nGROQ_API_KEY=\n")
        have = providers.keys(env, {})
        self.assertEqual(list(have), ["OPENROUTER_API_KEY"])
        config = self.root / ".gateway" / "config.json"
        self.assertEqual(providers.add(config, have), ["openrouter"])
        self.assertEqual(providers.add(config, have), [])
        written = config.read_text()
        self.assertEqual(sorted(json.loads(written)["providers"]), ["lmstudio", "openrouter"])      # one gateway, both
        config.write_text(written.replace('"client"', '"stray": "env.CLAUDE_CODE_OAUTH_TOKEN", "client"'))
        seen = {}
        local.gateway(self.root, run=lambda args, **k: seen.update(args=args, **k) or subprocess.CompletedProcess(args, 0, "", ""),
                      have={**have, "CLAUDE_CODE_OAUTH_TOKEN": "secret-two"})
        self.assertIn("OPENROUTER_API_KEY", seen["args"])
        for text in (config.read_text(), " ".join(seen["args"])):
            self.assertNotIn("secret", text)
        self.assertEqual(seen["env"]["OPENROUTER_API_KEY"], "secret-one")
        self.assertNotIn("CLAUDE_CODE_OAUTH_TOKEN", seen["args"])


class CalibrationTest(unittest.TestCase):
    def setUp(self):
        import local
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = (Path(self.tmp.name) / "mind-root").resolve()
        self.folder = local.create(self.root, "lmstudio/tiny")
        config = self.root / "graphboard.yaml"
        config.write_text(config.read_text() + "same: {decider: 'http://127.0.0.1:9'}\n")

    def say(self, name, p, model="stub", **k):
        import approval, same
        with unittest.mock.patch.object(same, "ask", lambda url, state: (p, model)), \
             unittest.mock.patch.object(approval, "mode", lambda folder: "auto"):
            return " ".join(approval.remember(self.folder, name, "machine", f"recalled | model | said {name}", **k))

    def held(self, name, p=0.5, **k):
        import approval
        self.assertIn("may be the same", self.say(name, p, **k))
        return approval.queue(self.folder)[-1]["id"]

    def labels(self):
        import calibrate, same
        return {r["new"]: r["label"] and (r["label"]["value"], r["label"]["who"], r["label"]["bulk"])
                for r in calibrate.read(same.record(self.folder))}

    def items(self):
        return {i["id"]: i for i in graphboard.build(self.folder)["items"]}

    def test_only_what_the_user_does_with_a_held_item_is_an_answer(self):
        import approval
        self.say("laser-cutter", 0.0)                                       # the first thing: nothing to ask about
        self.say("lathe", 0.01)                                             # surely new, saved without asking
        self.assertIn("send name=", self.say("the-laser", 0.97).lower())    # redirected
        self.assertEqual(self.labels(), {"lathe": None, "the-laser": None})
        approval.decide(self.folder, self.held("drill"), True, who="dashboard")
        approval.decide(self.folder, self.held("saw"), False, who="dashboard")
        self.assertEqual(self.labels()["drill"], (False, "dashboard", False))   # approved as new: different
        self.assertEqual(self.labels()["saw"], (None, "dashboard", False))      # rejected: not said which
        number = self.held("cutter", prop="watts", value="40")
        done = approval.same_as(self.folder, number, who="dashboard")
        self.assertIn("not carried over: watts: 40", done)
        self.assertEqual(self.labels()["cutter"], (True, "dashboard", False))
        self.assertNotIn("cutter", self.items())
        into = approval.items_of(self.folder)
        self.assertTrue(any("said cutter" in str(f.get("evidence")) for f in into.values()))
        self.assertEqual(approval.queue(self.folder), [])
        approval.undo(self.folder)                                          # an answer undone is no longer one
        self.assertIsNone(self.labels()["cutter"])
        approval.decide(self.folder, self.held("press"), True)              # nobody named: an agent's shell
        self.assertIsNone(self.labels()["press"])
        self.held("vice"); self.held("anvil")
        approval.decide(self.folder, "all", True, who="dashboard")          # all at once is not looking at each
        self.assertEqual(self.labels()["anvil"], (False, "dashboard", True))
        number = self.held("kiln")
        approval.save(self.folder, [{"set": "kiln", "type": "machine", "evidence": ["recalled | model | elsewhere"]}])
        approval.decide(self.folder, number, True, who="dashboard")         # saved meanwhile: nothing was judged
        self.assertIsNone(self.labels()["kiln"])

    def test_an_item_held_against_a_waiting_one_cannot_be_merged_yet(self):
        import approval
        note = graphboard.save_note(self.folder, "A laser.", "the user").relative_to(self.folder).as_posix()
        approval.remember(self.folder, "laser-cutter", "machine", f'stated | {note}:L3 | "A laser."')
        number = self.held("cutter")
        with self.assertRaisesRegex(ValueError, "approve it first"):
            approval.same_as(self.folder, number, who="dashboard")
        with self.assertRaises(ValueError):
            approval.same_as(self.folder, approval.queue(self.folder)[0]["id"], who="dashboard")   # not a held one

    def test_review_shows_the_question_and_records_where_it_was_answered(self):
        import approval, cms
        self.say("laser-cutter", 0.0)
        number = self.held("cutter")
        shown = dashboard.review(self.folder)
        self.assertIn("may be the same as laser-cutter", shown)
        self.assertIn("It is laser-cutter", shown)
        self.assertEqual(cms.data(self.folder)["waiting"][0]["same_as"], "laser-cutter")
        cms.act(self.folder, {"do": "same", "id": number})
        self.assertEqual(self.labels()["cutter"], (True, "content view", False))
        cms.act(self.folder, {"do": "approve", "id": self.held("drill")})
        self.assertEqual(self.labels()["drill"], (False, "content view", False))
        number = self.held("saw")
        out = io.StringIO()
        with contextlib.redirect_stdout(out), unittest.mock.patch.object(sys, "stdin", io.StringIO()):
            self.assertEqual(graphboard.main(["review", str(self.folder)]), 0)
            self.assertEqual(graphboard.main(["review", str(self.folder), "--approve", str(number)]), 0)
        self.assertIn("may be the same", out.getvalue())
        self.assertIsNone(self.labels()["saw"])                             # no terminal: nothing learned

    def test_the_method(self):
        import calibrate
        from cascode.calibration.fit import isotonic
        self.assertEqual(calibrate.needed(0.05), 73)
        self.assertGreater(calibrate.wilson_upper(0, 72), 0.05)
        self.assertLess(calibrate.wilson_upper(0, 73), 0.05)
        curve = isotonic([1, 2, 3, 4], [0, 1, 0, 1])
        self.assertEqual([curve(x) for x in (1, 2, 3, 4)], [0, 0.5, 0.5, 1])
        points = [(0.5 + i / 1000, True) for i in range(73)] + [(0.1, False)] * 20
        self.assertEqual(calibrate.widest(points, 0.05)["at"], 0.5)
        self.assertIsNone(calibrate.widest(points[1:], 0.05))
        easy = [(0.9 + i / 100000, True) for i in range(600)] + [(0.3, False)] * 10
        self.assertEqual(calibrate.widest(easy, 0.05)["at"], 0.9)          # many easy ones do not buy the doubtful

    @staticmethod
    def asked(n, p, value, basis="x", bulk=False, tag=""):
        label = {"value": value, "basis": basis, "who": "t", "when": "", "bulk": bulk}
        return [{"state": f"{tag}{p}-{value}-{i}", "p": p + i * 1e-6, "label": label} for i in range(n)]

    def test_lines_move_only_as_far_as_the_answers_carry_them(self):
        import calibrate
        fit = lambda records: calibrate.fit(records, 0.845, 0.05)
        line = lambda f, side: (f[side]["from"], round(f[side]["line"], 3))
        few = fit(self.asked(72, 0.6, True) + self.asked(72, 0.2, False))
        self.assertEqual((line(few, "yes"), line(few, "no")), (("shipped", 0.845), ("shipped", 0.05)))
        enough = self.asked(80, 0.6, True) + self.asked(80, 0.2, False)
        f = fit(enough)
        self.assertEqual((line(f, "yes"), line(f, "no")), (("answers", 0.6), ("answers", 0.2)))
        self.assertLess(f["yes"]["line"], 0.6)                              # the answer at the line is inside it
        self.assertGreater(f["no"]["line"], 0.2 + 79e-6)
        silent = fit(enough + self.asked(10, 0.1, None, "rejected"))        # rejections may be duplicates
        self.assertEqual((line(silent, "yes"), line(silent, "no")), (("answers", 0.6), ("shipped", 0.05)))
        bulk = fit(self.asked(80, 0.6, True, bulk=True) + self.asked(80, 0.2, False, bulk=True))
        self.assertEqual((bulk["answered"], bulk["yes"]["from"]), (0, "shipped"))
        self.assertEqual(fit([self.asked(1, 0.6, True)[0] for _ in range(80)])["answered"], 1)   # one question, 80 times
        bad = fit(self.asked(20, 0.9, False))
        self.assertEqual((line(bad, "yes"), line(bad, "no")), (("shipped", 0.845), ("shipped", 0.05)))
        low = fit(self.asked(80, 0.02, True))
        self.assertEqual((low["yes"]["from"], low["no"]["from"]), ("answers", "shipped"))
        self.assertLessEqual(low["no"]["line"], low["yes"]["line"])

    def test_lines_bind_to_model_and_wording_and_only_the_user_applies_them(self):
        import calibrate, same
        for records, p, value in ((80, 0.6, True), (80, 0.2, False)):
            for i in range(records):
                made = calibrate.decided(same.record(self.folder), same.KIND, same.WORDING_ID, "stub",
                                         {"n": f"{value}{i}"}, p, same.SAME, same.NEW, "ask", new=f"x{i}", item="y")
                calibrate.labelled(same.record(self.folder), made, value, "x", "t")
        err, out = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
             unittest.mock.patch.object(sys, "stdin", io.StringIO("apply\n")):
            self.assertEqual(graphboard.main(["calibrate", str(self.root)]), 0)
            self.assertEqual(graphboard.main(["calibrate", str(self.root), "--apply"]), 1)
        self.assertIn("80 the same, 80 different", out.getvalue())
        self.assertIn("run this yourself", err.getvalue())
        self.assertFalse(same.applied(self.root).exists())
        terminal = lambda text: unittest.mock.patch.object(sys, "stdin", type("T", (io.StringIO,), {"isatty": lambda s: True})(text))
        screen = type("T", (io.StringIO,), {"isatty": lambda s: True})
        for typed, there in (("no\n", False), ("apply\n", True)):
            with terminal(typed), contextlib.redirect_stdout(screen()):
                self.assertEqual(graphboard.main(["calibrate", str(self.root), "--apply"]), 0)
            self.assertEqual(same.applied(self.root).exists(), there)
        self.say("laser-cutter", 0.0)
        self.assertIn("send name=", self.say("a", 0.7).lower())             # this model: its own lines
        self.assertIn("saved", self.say("b", 0.1))
        self.assertIn("may be the same", self.say("c", 0.7, model="other"))   # another model: the shipped ones
        self.assertIn("may be the same", self.say("d", 0.1, model="other"))
        with unittest.mock.patch.object(same, "WORDING_ID", "refer-2"):
            self.assertIn("may be the same", self.say("e", 0.7))
        used = [r for r in calibrate.read(same.record(self.folder)) if r.get("new") == "a"][0]
        self.assertEqual(round(used["thresholds"]["yes_above"], 3), 0.6)
        self.assertEqual(used["format"], "decision/1")
        shown = io.StringIO()
        with contextlib.redirect_stdout(shown):
            graphboard.main(["calibrate", str(self.root)])
            graphboard.main(["calibrate", str(self.root), "--records"])
        self.assertIn("(applied)", shown.getvalue())
        self.assertIn('"label": {"value": true', shown.getvalue())


class BenchTest(unittest.TestCase):
    def setUp(self):
        sys.path.insert(0, str(Path(__file__).resolve().parent / "bench"))
        import run
        self.run_ = run

    def test_every_case_seeds_cleanly_and_a_blank_result_is_scored(self):
        ids = [c["id"] for c in self.run_.cases()]
        self.assertEqual(len(ids), len(set(ids)))
        for case in self.run_.cases():
            with tempfile.TemporaryDirectory() as root:
                folder = self.run_.prepare(root, case, {"name": "claude-test"})
                seen = self.run_.snapshot(folder)
                wrong = self.run_.grade(case, seen, seen, "Which one?")
                if case["kind"] == "ambiguity" and case["expect"].get("asks"):
                    self.assertEqual(wrong, [], case["id"])
                if case["expect"].get("new", [0])[0] > 0:
                    self.assertTrue(wrong, case["id"])

    def test_padding_makes_a_map_large_and_is_not_graded(self):
        import local
        case = next(c for c in self.run_.cases() if c["kind"] == "identity" and c.get("seed"))
        with tempfile.TemporaryDirectory() as root:
            folder = self.run_.prepare(root, case, {"name": "claude-test"}, pad=80, settings={"recall": False})
            self.assertEqual(len(graphboard.build(folder)["items"]), 81 + len(case["seed"]))
            self.assertEqual(sorted(self.run_.snapshot(folder)), sorted(s[0] for s in case["seed"]))
            self.assertNotIn("recall", local.memory(folder, message=case["say"]).lower().split("items on the board")[1][:80])
            (Path(root) / local.CONFIG).write_text("model: {name: claude-test}\n")
            recalled = local.memory(folder, message=case["say"])
            self.assertLess(recalled.count("(thing)"), 40)

    def test_a_run_keeps_what_same_or_new_answered(self):
        import same
        case = next(c for c in self.run_.cases() if c["kind"] == "identity" and c.get("seed"))
        with tempfile.TemporaryDirectory() as root:
            folder = self.run_.prepare(root, case, {"name": "claude-test"}, settings={"same": {"decider": "http://127.0.0.1:9"}})
            self.assertEqual(self.run_.asked(folder), [])
            with unittest.mock.patch.object(same, "ask", lambda url, state: (0.5, "stub")):
                same.check(folder, {"name": "x", "type": "t", "title": "x"}, [{"name": "y", "type": "t", "title": "y", "known": ""}], "m")
            self.assertEqual(self.run_.asked(folder), [["x", "y", 0.5, "ask"]])

    def test_grading_catches_duplicates_and_direction(self):
        item = lambda i, rel=None: {"id": i, "title": i, "type": "machine", "rel": rel or {}, "fields": {}}
        case = next(c for c in self.run_.cases() if c["id"] == "link-needs")
        before = {"laser-cutter": item("laser-cutter")}
        good = {"laser-cutter": item("laser-cutter", {"needs": ["fume-extractor"]}), "fume-extractor": item("fume-extractor")}
        backwards = {"laser-cutter": item("laser-cutter"), "fume-extractor": item("fume-extractor", {"needs": ["laser-cutter"]})}
        self.assertEqual(self.run_.grade(case, before, good, "ok"), [])
        self.assertTrue(self.run_.grade(case, before, backwards, "ok"))


class RecallTest(unittest.TestCase):
    """The tuning half of bench/recall.yaml, no model: every case but the synonyms comes back whole, and taking any
    part of recall.py out loses one."""

    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, str(Path(__file__).resolve().parent / "bench"))
        import recall_score
        cls.score = recall_score
        cls.tmp = tempfile.TemporaryDirectory()
        cls.bench = recall_score.load()
        cls.folder = recall_score.seed(cls.tmp.name, "tune", cls.bench, cls.bench["filler"]["count"])
        cls.data = graphboard.build(cls.folder)
        cls.rows = recall_score.run({"tune": (cls.folder, cls.data)}, cls.bench, "recall", "tune", blocks=False)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        self.config = self.folder.parent / "graphboard.yaml"
        self.addCleanup(self.config.unlink, missing_ok=True)

    def test_what_words_and_links_can_find_comes_back(self):
        asked = [r for r in self.rows if "at" in r and r["kind"] != "synonym"]
        self.assertEqual([r["id"] for r in asked if not r["whole"]], [])
        self.assertEqual([r["id"] for r in self.rows if r.get("quiet")], [])
        self.assertLessEqual(sum(r["crowded"] for r in self.rows if "at" in r), 1)      # the second step to a supplier

    def test_every_part_is_needed_by_some_case(self):
        for part in self.score.PARTS:
            with self.subTest(part), self.score.without(part):
                rows = self.score.run({"tune": (self.folder, self.data)}, self.bench, "recall", "tune", blocks=False)
                self.assertNotEqual(self.score.broke(self.rows, rows), [])

    def test_a_large_memory_holds_what_bears_on_the_message_and_a_small_one_everything(self):
        import local
        sent = local.memory(self.folder, [], "something keeps tripping the breaker")
        self.assertIn("- compressor (machine)", sent)
        self.assertIn('(written: "It keeps tripping the breaker.")', sent)
        self.assertNotIn("- sofa", sent)
        self.assertIn(f"Items on the board ({len(self.data['items'])})", sent)
        self.assertIn("(none stood out)", local.memory(self.folder, [], "hi there"))
        turns = [{"who": "you", "text": "tell me about the kayak"}, {"who": "cost", "text": "x"}]
        self.assertIn("- kayak (boat)", local.memory(self.folder, turns, "how old is it?"))
        note = graphboard.save_note(self.folder, "the couch is torn, my sofa", "the user").relative_to(self.folder).as_posix()
        self.assertIn("- sofa (furniture)", local.prompt(self.folder, "the sofa is torn", note))
        with unittest.mock.patch.object(local, "SMALL", len(self.data["items"])):
            whole = local.memory(self.folder, [], "the sofa")
        self.assertEqual(whole.count("\n- "), len(self.data["items"]))
        self.assertNotIn("bear on this message", whole)
        self.config.write_text("recall: false\n")
        off = local.memory(self.folder, [], "the sofa")
        self.assertIn("... more: use `search`", off)
        self.assertEqual(off.count("\n- "), local.SMALL + 1)
        self.assertIn("mcp__graphboard__recall", local.chat_command(self.folder, "claude", "hi", {"name": "x", "gateway": "g"}))

    def test_embeddings_are_optional_local_and_fall_back(self):
        import recall
        asked = []

        def server(url, body=None):
            asked.append(url)
            if body is None:
                return {"data": [{"id": "other"}, {"id": "text-embedding-embeddinggemma-test"}]}
            self.assertEqual(body["model"], "text-embedding-embeddinggemma-test")
            alike = lambda line: [1.0, 0.0] if "Sofa" in line or "couch" in line else [0.0, 1.0]
            return {"data": [{"index": n, "embedding": alike(line)} for n, line in enumerate(body["input"])]}

        ids = lambda found: [e["id"] for e in found["items"]]
        self.assertNotIn("sofa", ids(recall.recall(self.folder, "the couch", data=self.data)))
        self.config.write_text("recall: {embeddings: 'http://127.0.0.1:9'}\n")
        with unittest.mock.patch.object(recall, "send", server):
            found = recall.recall(self.folder, "the couch", data=self.data)
            self.assertEqual((ids(found)[0], found["method"], len(ids(found))), ("sofa", "words+embeddings", recall.NEAREST))
            asked.clear()
            recall.recall(self.folder, "the couch", data=self.data)
            self.assertEqual(len(asked), 2)                         # the model's name and the question: items are kept
            asked.clear()
            recall.recall(self.folder, "hi there", data=self.data)
            self.assertEqual(asked, [])
        found = recall.recall(self.folder, "the sofa", data=self.data)          # nobody is listening on port 9
        self.assertEqual((ids(found)[0], found["method"]), ("sofa", "words"))
        self.assertIn("embeddings not used", found["note"])
        import local
        self.assertIn("embeddings not used", local.memory(self.folder, [], "the sofa"))
        for bad in ("recall: {embeddings: 'http://embed.example.com'}\n", "recall: yes please\n"):
            self.config.write_text(bad)
            with self.assertRaises(ValueError):
                recall.recall(self.folder, "the couch", data=self.data)

    def test_the_server_is_not_followed_elsewhere(self):
        import recall
        reached = []

        class Away(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a): pass

            def do_GET(self):
                reached.append(self.path)
                self.send_response(302 if self.path == "/v1/models" else 200)
                self.send_header("Location", "/elsewhere")
                self.end_headers()
                self.wfile.write(b"{}")

        httpd = http.server.HTTPServer(("127.0.0.1", 0), Away)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        with unittest.mock.patch.dict(os.environ, {"http_proxy": "http://127.0.0.1:9", "no_proxy": ""}):
            with self.assertRaises(urllib.error.HTTPError):
                recall.send(f"http://127.0.0.1:{httpd.server_address[1]}/v1/models")
        self.assertEqual(reached, ["/v1/models"])

    def test_what_was_only_recalled_is_not_a_quote_and_a_friend_is_not_the_user(self):
        import recall
        self.assertEqual(recall.recall(self.folder, "seeded for a test", data=self.data)["items"], [])
        item = lambda name, quote: {"id": name.lower(), "type": "person", "title": name, "fields": {},
                                    "evidence": [{"trust": "stated", "source": "notes/a.md:L3", "quote": quote}]}
        people = recall.people([item("Priya", '"I am Priya\'s neighbour"'), item("Noor", '"call me Noor"')], {})
        self.assertEqual(people, ("noor", None))

    def test_the_user_can_be_named_in_the_settings(self):
        import recall
        self.config.write_text("recall: {speaker: leo, self: marta}\n")
        ids = [e["id"] for e in recall.recall(self.folder, "do you know what I like?", data=self.data)["items"]]
        self.assertEqual(sorted(ids[:2]), ["leo", "marta"])

    def test_recall_answers_in_json_by_command_and_over_mcp(self):
        import subprocess
        run = lambda *args, **k: subprocess.run([sys.executable, str(HERE / "recall.py"), *args], capture_output=True, text=True, **k)
        by_argument = json.loads(run(str(self.folder), "ring Okonkwo").stdout)
        self.assertEqual(by_argument["items"][0]["id"], "dana-okonkwo")
        request = json.dumps({"message": "how old is it?", "said": ["tell me about the kayak"], "limit": 1})
        self.assertEqual([e["id"] for e in json.loads(run(str(self.folder), input=request).stdout)["items"]], ["kayak"])
        wrong = run(str(self.folder.parent), "x")
        self.assertEqual((wrong.returncode, "not a board folder" in json.loads(wrong.stdout)["error"]), (1, True))
        from mcp import Client
        import mcp_server

        async def call():
            async with Client(mcp_server.server(self.folder)) as client:
                return (await client.call_tool("recall", {"message": "ring Okonkwo", "limit": 2})).content[0].text
        self.assertEqual(json.loads(asyncio.run(call()))["items"][0]["id"], "dana-okonkwo")


class AgentTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        import agent
        self.memory = agent.memory(self.root)
        self.note = graphboard.save_note(self.memory, "I prefer short replies. Dana runs billing.").name
        self.q = lambda words: f'stated | notes/{self.note}:L3 | "{words}"'

    def ids(self):
        return sorted(i["id"] for i in graphboard.build(self.memory)["items"])

    def test_the_setting_decides_what_saves(self):
        import approval
        dana = {"set": "dana", "type": "person", "title": "Dana", "evidence": [self.q("Dana runs billing")]}
        guess = {"set": "billing", "type": "topic", "evidence": [f'inferred | notes/{self.note}:L3 | "Dana runs billing"']}
        approval.submit(self.memory, [dana, guess])
        self.assertEqual((self.ids(), [w["kind"] for w in approval.queue(self.memory)]), (["dana"], ["inferred"]))
        # Rewriting or removing what exists waits; adding a quote to it does not.
        approval.submit(self.memory, [{"set": "dana", "title": "Dan"}, {"set": "dana", "add_evidence": [self.q("runs billing")]}])
        self.assertEqual([w["kind"] for w in approval.queue(self.memory)], ["inferred", "change"])
        self.assertEqual(approval.submit(self.memory, [{"drop": "dana"}], setting="review")[0].split(" (")[0], "waiting for the user")
        approval.decide(self.memory, 1, True)
        approval.decide(self.memory, 2, False)
        self.assertEqual((self.ids(), len(approval.queue(self.memory))), (["billing", "dana"], 1))
        approval.undo(self.memory)
        self.assertEqual(self.ids(), ["dana"])
        import ledger
        done = [(r["op"], r["activity"]) for r in ledger.lines(self.memory)]
        self.assertTrue({("observe", "edit"), ("observe", "queue"), ("decide", "approve"), ("decide", "reject"),
                         ("decide", "undo")} <= set(done), done)
        self.assertFalse((self.memory / ".graphboard/log.jsonl").exists())

    def test_what_leans_on_a_waiting_change_waits_too(self):
        import approval
        approval.submit(self.memory, [{"define_type": "team"},
                                      {"set": "ops", "type": "team", "evidence": [self.q("Dana runs billing")]}])
        self.assertEqual((self.ids(), len(approval.queue(self.memory))), ([], 2))
        approval.decide(self.memory, "all", True)
        self.assertEqual(self.ids(), ["ops"])

    def test_hooks_keep_words_but_not_secrets(self):
        import agent
        before = len(list((self.memory / "notes").glob("2*.md")))
        for said in ("/clear", "off the record: x", "my password: hunter2", "key sk-abcdefghijklmnopqrstu"):
            agent.at_prompt(self.memory, {"prompt": said})
        self.assertEqual(len(list((self.memory / "notes").glob("2*.md"))), before)
        self.assertIn("notes/", agent.at_prompt(self.memory, {"prompt": "We ship on Fridays."}))
        self.assertIn("Long-term memory", agent.at_start(self.memory))

    def test_the_self_map_follows_the_code_and_keeps_what_was_added(self):
        import selfmap, subprocess
        code = self.root / "code"
        code.mkdir()
        subprocess.run(["git", "init", "-q", str(code)], check=True)
        (code / "a.py").write_text('"""Does the thing."""\nimport b\n')
        (code / "b.py").write_text("x = 1\n")
        folder = self.root / "self"
        selfmap.refresh(folder, code)
        graphboard.edit_map(folder, [{"set": "store", "type": "slot", "evidence": ["recalled | model | needed"]},
                                 {"set": "b-py", "needs": "store", "add_evidence": ['stated | material/code/b.py:L1 | "x = 1"']}])
        (code / "b.py").write_text("# moved\nx = 1\n")
        selfmap.refresh(folder, code)
        data = graphboard.build(folder)
        items = {i["id"]: i for i in data["items"]}
        self.assertEqual((data["problems"], items["a-py"]["fields"]["description"], items["b-py"]["rel"]["needs"]),
                         ([], "Does the thing.", ["store"]))
        (code / "a.py").unlink()
        selfmap.refresh(folder, code)
        self.assertEqual(sorted(i["id"] for i in graphboard.build(folder)["items"]), ["b-py", "store"])

    def test_a_folder_holding_only_skills_still_gets_a_memory_map(self):
        import agent
        root = self.root / "fresh"
        (root / "memory/skills").mkdir(parents=True)
        (root / "memory/notes").mkdir()
        (root / "memory/notes/said.md").write_text("kept\n")
        folder = agent.memory(root)
        self.assertTrue((folder / "client.yaml").is_file() and (folder / "skills").is_dir())
        self.assertEqual((folder / "notes/said.md").read_text(), "kept\n")
        self.assertEqual(agent.memory(root), folder)

    def test_a_second_agent_folder_gets_its_own_workspace_branch(self):
        import agent, subprocess
        code = self.root / "code2"
        code.mkdir()
        git = lambda *a: subprocess.run(["git", "-C", str(code), "-c", "user.name=t", "-c", "user.email=t@t", *a],
                                        check=True, capture_output=True)
        git("init", "-q")
        (code / "a").write_text("x")
        git("add", "a")
        git("commit", "-qm", "a")
        one, two = (agent.workspace(self.root / n, code) for n in ("one", "two"))
        self.assertEqual(agent.branch_of(one), "self/workspace")
        self.assertRegex(agent.branch_of(two), r"^self/workspace-[0-9a-f]{6}$")
        shutil.rmtree(two)
        self.assertEqual(agent.workspace(self.root / "two", code), two)

    def test_the_workspace_holds_the_running_code(self):
        import agent, subprocess
        code = self.root / "code"
        code.mkdir()
        git = lambda *a: subprocess.run(["git", "-C", str(code), "-c", "user.email=t@example.test", "-c", "user.name=t", *a],
                                        check=True, capture_output=True)
        git("init", "-q")
        (code / "a.py").write_text("x = 1\n")
        with self.assertRaises(ValueError):
            agent.workspace(self.root, code)
        git("add", "-A"), git("commit", "-qm", "one")
        work = agent.workspace(self.root, code)
        (code / "a.py").write_text("x = 2\n")
        git("commit", "-qam", "two")
        agent.workspace(self.root, code)
        self.assertEqual((work / "a.py").read_text(), "x = 2\n")

    def test_the_agent_launch_guards_the_maps(self):
        import agent
        with unittest.mock.patch.object(agent, "workspace", lambda root: root / "work"):
            args, work = agent.command(self.root, "claude")
        settings = json.loads(args[args.index("--settings") + 1])
        self.assertTrue(any("memory" in rule for rule in settings["permissions"]["deny"]))
        self.assertEqual(args[args.index("--permission-mode") + 1], "manual")
        self.assertEqual(sorted(json.loads(args[args.index("--mcp-config") + 1])["mcpServers"]), ["memory", "self"])
        self.assertEqual(graphboard.build(self.root / "self")["problems"], [])

    def test_the_agent_takes_extra_servers_from_a_file_and_allows_only_what_is_listed(self):
        import agent
        (self.root / "agent-servers.json").write_text(json.dumps(
            {"mcpServers": {"cascode": {"command": "cascode", "args": ["mcp"]}}, "allow": {"cascode": ["skills", "decide"]}, "plugins": ["/x/morphogen"]}))
        with unittest.mock.patch.object(agent, "workspace", lambda root: root / "work"):
            args, work = agent.command(self.root, "claude")
        self.assertEqual(sorted(json.loads(args[args.index("--mcp-config") + 1])["mcpServers"]), ["cascode", "memory", "self"])
        allowed = args[args.index("--allowedTools") + 1:]
        self.assertIn("mcp__cascode__decide", allowed)
        self.assertNotIn("mcp__cascode__refit", allowed)
        self.assertEqual(args[args.index("--plugin-dir") + 1], "/x/morphogen")
        (self.root / "agent-servers.json").write_text(json.dumps({"mcpServers": {"memory": {"command": "x"}}}))
        with unittest.mock.patch.object(agent, "workspace", lambda root: root / "work"), self.assertRaises(ValueError):
            agent.command(self.root, "claude")

    def test_the_operator_can_add_folders_and_allow_tools_there_but_not_inside_the_boards(self):
        import agent
        skills = self.root / "skills"
        (self.root / "agent-servers.json").write_text(json.dumps(
            {"dirs": [str(skills)], "tools": [f"Edit({skills}/**)", f"Bash(git -C {skills} *)"]}))
        with unittest.mock.patch.object(agent, "workspace", lambda root: root / "work"):
            args, work = agent.command(self.root, "claude")
        self.assertIn(str(skills), [args[i + 1] for i, a in enumerate(args) if a == "--add-dir"])
        allowed = args[args.index("--allowedTools") + 1:]
        self.assertIn(f"Edit({skills}/**)", allowed)
        self.assertIn(f"Bash(git -C {skills} *)", allowed)
        (self.root / "agent-servers.json").write_text(json.dumps({"dirs": [str(self.root / "memory" / "skills")]}))
        with unittest.mock.patch.object(agent, "workspace", lambda root: root / "work"), self.assertRaises(ValueError):
            agent.command(self.root, "claude")


class BoardTest(unittest.TestCase):
    def test_what_waits_is_seen_only_after_a_decision(self):
        from board import Board
        with tempfile.TemporaryDirectory() as root:
            graphboard.new_client(Path(root), "Nex", pack="general")
            here = Board(Path(root) / "nex")
            here.observe([{"define_type": "thing", "term": "thing", "note": "a test type"},
                          {"set": "pump", "type": "thing", "evidence": ["recalled | model | a test"]}])
            self.assertEqual(here.items()["items"], [])
            here.decide("approve", "all")
            self.assertEqual([i["id"] for i in here.items()["items"]], ["pump"])
            here.decide("undo")
            self.assertEqual(here.items()["items"], [])
            with self.assertRaises(ValueError):
                here.decide("maybe")


class LedgerTest(unittest.TestCase):
    """The record of every operation on a board (ledger.py), one writer at a time, and who did each."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.folder = graphboard.new_client(self.root, "Mem", pack="general")
        self.line = "recalled | model | a test"

    def settings(self, **ledger):
        info = yaml.safe_load((self.folder / "client.yaml").read_text())
        (self.folder / "client.yaml").write_text(yaml.safe_dump({**info, "approve": "auto", "ledger": ledger}))

    def work(self):
        """Saves, a wait and its approval, a rejection, a rename and an undo."""
        import approval
        approval.submit(self.folder, [{"define_type": "thing"}, {"set": "saw", "type": "thing", "evidence": [self.line]}], setting="review")
        approval.decide(self.folder, "all", True)
        approval.submit(self.folder, [{"set": "saw", "colour": "red"}], setting="auto")
        approval.submit(self.folder, [{"set": "saw", "colour": "blue"}], setting="auto")
        approval.submit(self.folder, [{"rename": "saw", "to": "bandsaw"}], setting="auto")
        approval.undo(self.folder)
        approval.submit(self.folder, [{"set": "drill", "type": "thing", "evidence": [self.line]}], setting="review")
        approval.decide(self.folder, "all", False)

    def board(self):
        return (self.folder / "board.yaml").read_text()

    def test_each_line_is_hashed_and_chained_and_a_changed_line_is_caught(self):
        import ledger
        self.settings(chain="on")
        self.work()
        rows = ledger.lines(self.folder)
        self.assertEqual([r["seq"] for r in rows], list(range(1, len(rows) + 1)))
        self.assertEqual([(r["op"], r["activity"]) for r in rows],
                         [("observe", "queue"), ("decide", "approve"), ("observe", "edit"), ("observe", "edit"),
                          ("observe", "edit"), ("decide", "undo"), ("observe", "queue"), ("decide", "reject")])
        self.assertEqual(rows[5]["restores"], 5)
        self.assertTrue(all(r["body_hash"].startswith("sha256:") and r["prev"].startswith("sha256:") for r in rows))
        self.assertEqual(ledger.verify(self.folder), (True, []))
        path = ledger.segments(self.folder)[-1]
        kept = path.read_text()
        path.write_text(kept.replace('"agent": "person"', '"agent": "mallory"', 1))       # a body changed
        ok, problems = ledger.verify(self.folder)
        self.assertFalse(ok)
        self.assertIn("seq 1: its body does not match its body_hash", problems)
        first = json.loads(kept.splitlines()[0])                                          # and hashed again
        first["agent"] = "mallory"
        first["body_hash"] = ledger.digest(ledger.canonical({k: v for k, v in first.items() if k not in ("body_hash", "prev")}))
        path.write_text("\n".join([json.dumps(first), *kept.splitlines()[1:]]) + "\n")
        ok, problems = ledger.verify(self.folder)
        self.assertEqual((ok, problems), (False, ["seq 2: prev does not match the line before it"]))

    def test_segments_rotate_and_the_chain_runs_across_them(self):
        import ledger
        self.assertEqual(ledger.limit("50 MB"), (50 * 1024 ** 2, None))
        self.assertEqual(ledger.limit("10 KB"), (10240, None))
        self.assertEqual(ledger.limit("1000 lines"), (None, 1000))
        with self.assertRaises(ValueError):
            ledger.limit("lots")
        self.settings(chain="on", rotate="3 lines")
        self.work()
        names = [p.name for p in ledger.segments(self.folder)]
        self.assertEqual(names, ["000001.jsonl.gz", "000002.jsonl.gz", "000003.jsonl"])
        parts = [ledger.read(p) for p in ledger.segments(self.folder)]
        self.assertEqual([len(p) for p in parts], [3, 3, 2])
        for before, after in zip(parts, parts[1:]):           # each segment's first line chains to the last before it
            self.assertEqual(after[0]["prev"], ledger.digest(before[-1]["body_hash"] + before[-1]["prev"]))
        self.assertEqual(ledger.verify(self.folder), (True, []))
        self.assertEqual(ledger.replay(self.folder), self.board())
        self.assertEqual([r["seq"] for r in ledger.lines(self.folder, since=6)], [7, 8])

    def test_the_chain_is_off_by_default_here_and_on_for_a_shared_board(self):
        import ledger
        self.assertFalse(ledger.chained(self.folder))         # a temporary folder: no git remote
        info = yaml.safe_load((self.folder / "client.yaml").read_text())
        (self.folder / "client.yaml").write_text(yaml.safe_dump({**info, "shared": True}))
        self.assertTrue(ledger.chained(self.folder))
        (self.root / "graphboard.yaml").write_text("ledger: {chain: off}\n")      # the instance's default
        (self.folder / "client.yaml").write_text(yaml.safe_dump(info))
        self.assertFalse(ledger.chained(self.folder))
        line = ledger.append(self.folder, "observe", "person", "test")
        self.assertNotIn("prev", line)
        self.assertEqual(ledger.verify(self.folder), (True, []))

    def test_compaction_drops_old_see_bodies_and_keeps_the_chain(self):
        import datetime, ledger
        self.settings(chain="on", rotate="2 lines", compact={"see": "90d"})
        old = (datetime.datetime.now().astimezone() - datetime.timedelta(days=100)).isoformat(timespec="seconds")
        with unittest.mock.patch.object(ledger, "now", lambda: old):
            for n in range(3):
                ledger.append(self.folder, "see", "planner", "window", held=[f"old claim {n}"])
        for n in range(3):
            ledger.append(self.folder, "see", "planner", "window", held=[f"new claim {n}"])
        ledger.append(self.folder, "observe", "planner", "edit", changes=[])
        rows = ledger.lines(self.folder, see=True)
        self.assertEqual([r["seq"] for r in rows], ["s1", "s2", "s3", "s4", "s5", "s6"])
        self.assertEqual([bool(r.get("compacted")) for r in rows], [True, True, True, False, False, False])
        self.assertEqual(set(rows[0]), {"seq", "at", "op", "agent", "body_hash", "prev", "compacted"})
        self.assertEqual(rows[3]["held"], ["new claim 0"])
        self.assertEqual([r["seq"] for r in ledger.lines(self.folder)], [1])       # see lines count apart
        self.assertEqual(ledger.verify(self.folder), (True, []))

    def test_replaying_the_ledger_gives_the_board_back(self):
        import approval, history, ledger
        with history.on("2026-01-05"), unittest.mock.patch.object(ledger, "now", lambda: "2026-01-05T10:00:00+00:00"):
            approval.submit(self.folder, [{"define_type": "tool"}, {"set": "lathe", "type": "tool", "colour": "grey",
                                                                    "evidence": [self.line]}], setting="auto")
            approval.submit(self.folder, [{"set": "lathe", "colour": "green"}], setting="auto")     # was: until that day
        self.work()
        self.assertIn("until: '2026-01-05'", self.board())
        self.assertEqual(ledger.replay(self.folder), self.board())
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(graphboard.main(["ledger", str(self.folder), "--verify"]), 0)
        self.assertIn("replay: gives board.yaml back", out.getvalue())
        # A line whose changes no longer apply is named.
        path = ledger.segments(self.folder)[-1]
        rows = path.read_text().splitlines()
        third = json.loads(rows[2])
        third["changes"] = [{"set": "lathe", "partOf": "nowhere"}]
        path.write_text("\n".join([*rows[:2], json.dumps(third), *rows[3:]]) + "\n")
        with self.assertRaises(ledger.Diverged) as caught:
            ledger.replay(self.folder)
        self.assertEqual(caught.exception.seq, 3)

    def test_a_hand_edit_is_recorded_as_the_persons(self):
        import approval, ledger
        self.work()
        (self.folder / "board.yaml").write_text(self.board().replace("blue", "teal"))
        with contextlib.redirect_stdout(io.StringIO()) as out:          # not yet recorded: replay differs
            self.assertEqual(graphboard.main(["ledger", str(self.folder), "--verify"]), 1)
        self.assertIn("differs", out.getvalue())
        approval.submit(self.folder, [{"set": "chisel", "type": "thing", "evidence": [self.line]}], setting="auto")
        hand, after = ledger.lines(self.folder)[-2:]
        self.assertEqual((hand["op"], hand["agent"], hand["activity"]), ("observe", "person", "hand-edit"))
        self.assertIn("teal", hand["text"])
        self.assertEqual((after["activity"], after["changes"][0]["set"]), ("edit", "chisel"))
        self.assertEqual(ledger.replay(self.folder), self.board())
        self.assertIn("teal", self.board())

    def test_a_board_from_before_the_ledger_starts_it(self):
        import approval, ledger
        graphboard.edit_map(self.folder, [{"define_type": "thing"}, {"set": "a", "type": "thing", "evidence": [self.line]}])
        (self.folder / ".graphboard").mkdir()
        (self.folder / ".graphboard/log.jsonl").write_text(json.dumps({"at": "2026-12-01T10:00:00", "action": "saved",
                                                                       "change": {"set": "a", "type": "thing"}}) + "\n")
        from board import Board
        self.assertEqual([(r["op"], r["activity"], r["change"]["set"]) for r in Board(self.folder).log(5)], [("observe", "edit", "a")])
        approval.submit(self.folder, [{"set": "b", "type": "thing", "evidence": [self.line]}], setting="auto")
        self.assertEqual([r["activity"] for r in Board(self.folder).log(5)], ["start", "edit"])
        self.assertEqual(ledger.replay(self.folder), self.board())

    def test_two_writers_on_one_field_one_lands_the_other_is_told(self):
        import approval, ledger
        from board import Board
        approval.submit(self.folder, [{"define_type": "thing"}, {"set": "saw", "type": "thing", "colour": "green",
                                                                 "evidence": [self.line]}], setting="auto")
        read = ledger.last(self.folder)["seq"]
        gate, said = threading.Barrier(2), {}

        def write(who, colour):
            gate.wait()
            said[who] = Board(self.folder, who).observe([{"set": "saw", "colour": colour},
                                                         {"set": f"{who}-bench", "type": "thing", "evidence": [self.line]}],
                                                        setting="auto", based_on=read)
        workers = [threading.Thread(target=write, args=args) for args in (("alice", "red"), ("bob", "blue"))]
        for w in workers:
            w.start()
        for w in workers:
            w.join()
        items = {i["id"]: i for i in graphboard.build(self.folder)["items"]}
        won = items["saw"]["fields"]["colour"]
        lost = {"red": "bob", "blue": "alice"}[won]
        self.assertTrue(said[lost][0].startswith(f"refused, stale: saw colour is now '{won}'"), said[lost])
        self.assertEqual({"alice-bench", "bob-bench"} <= set(items), True)       # the other change still went
        rows = ledger.lines(self.folder)
        self.assertEqual(sorted(r["agent"] for r in rows[-2:]), ["alice", "bob"])
        self.assertEqual(ledger.replay(self.folder), self.board())
        # A field the item did not have, or a new item, is never stale; based_on on the change itself counts too.
        self.assertEqual(Board(self.folder, "carol").observe([{"set": "saw", "size": "big", "based_on": read}], setting="auto"),
                         ["saved: changed saw"])
        refused = Board(self.folder, "carol").observe([{"set": "saw", "colour": "pink", "based_on": read}], setting="auto")
        self.assertTrue(refused[0].startswith("refused, stale"), refused)
        newest = ledger.last(self.folder)["seq"]
        self.assertEqual(Board(self.folder, "carol").observe([{"set": "saw", "colour": "pink"}], setting="auto", based_on=newest),
                         ["saved: changed saw"])

    def test_who_comes_from_the_connection_not_the_request(self):
        import approval, ledger
        from board import Board
        Board(self.folder, "planner").observe([{"define_type": "thing"},
                                               {"set": "pump", "type": "thing", "agent": "mallory", "evidence": [self.line]}],
                                              setting="auto")
        self.assertEqual({r["agent"] for r in ledger.lines(self.folder)}, {"planner"})
        changes = self.folder / "changes.yaml"
        changes.write_text("- {set: pump, title: The pump}\n")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(graphboard.main(["edit", str(self.folder), str(changes), "--actor", "script"]), 0)
            changes.write_text("- {set: pump, title: The big pump}\n")
            self.assertEqual(graphboard.main(["edit", str(self.folder), str(changes)]), 0)
        self.assertEqual([r["agent"] for r in ledger.lines(self.folder)][-2:], ["script", "person"])
        import getpass
        (self.root / "graphboard.yaml").write_text(yaml.safe_dump({"people": {"pete": {"os_user": getpass.getuser()}}}))
        self.assertEqual(ledger.person(self.folder), "pete")
        approval.submit(self.folder, [{"set": "pump", "colour": "red"}], setting="auto")
        self.assertEqual(ledger.last(self.folder)["agent"], "pete")

    def test_over_mcp_the_actor_is_fixed_at_start_and_the_ledger_is_readable(self):
        from mcp import Client
        import ledger, mcp_server

        async def run():
            async with Client(mcp_server.server(self.folder, actor="planner")) as client:
                await client.call_tool("edit", {"changes": [{"define_type": "thing"},
                                                            {"set": "pump", "type": "thing", "evidence": [self.line]}]})
                await client.call_tool("edit", {"changes": [{"set": "valve", "type": "thing", "evidence": [self.line]}],
                                                "agent": "person"})
                result = await client.call_tool("ledger", {"since": 0, "limit": 10})
                return result.content[0].text
        shown = [json.loads(l) for l in asyncio.run(run()).splitlines()]
        self.assertEqual([r["seq"] for r in shown], [r["seq"] for r in ledger.lines(self.folder)])
        self.assertEqual({r["agent"] for r in ledger.lines(self.folder)}, {"planner"})

    def test_the_cli_verify_fails_once_a_line_is_changed(self):
        import ledger
        self.work()
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(graphboard.main(["ledger", str(self.folder), "--verify"]), 0)
        self.assertIn("chain: whole", out.getvalue())
        self.assertIn("decide/undo", out.getvalue())
        path = ledger.segments(self.folder)[-1]
        path.write_text(path.read_text().replace('"colour": "red"', '"colour": "pink"', 1))
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(graphboard.main(["ledger", str(self.folder), "--verify"]), 1)
        self.assertIn("chain: broken", out.getvalue())

    def test_history_is_on_the_content_screen_and_over_http(self):
        import cms
        self.work()
        history = cms.data(self.folder)["history"]
        self.assertTrue(history["ok"])
        self.assertEqual(history["lines"][0]["activity"], "reject")                 # newest first
        self.assertIn("rejected 1: set drill", history["lines"][0]["what"])
        self.assertNotIn("recent", cms.data(self.folder))
        httpd = dashboard.server(self.root, 0)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        with urllib.request.urlopen(f"http://127.0.0.1:{httpd.server_address[1]}/c/mem/ledger?since=6") as r:
            got = json.loads(r.read())
        self.assertEqual(([l["seq"] for l in got["lines"]], got["ok"]), ([7, 8], True))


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

    def test_review_page_approves_and_sets_the_mode(self):
        import approval
        self.call("/new", {"pack": "general", "name": "Demo"})
        folder = self.root / "demo"
        approval.submit(folder, [{"set": "x", "type": "slot", "evidence": ["recalled | model | why"]}])
        self.assertIn("set x", self.call("/c/demo/review")[1])
        self.assertEqual(self.call("/c/demo/review", {"do": "approve", "id": "1"}, {"Origin": "http://evil.example"})[0], 403)
        self.call("/c/demo/review", {"do": "approve", "id": "1"})
        self.assertEqual(len(graphboard.build(folder)["items"]), 1)
        self.call("/c/demo/review", {"do": "mode", "id": "review"})
        self.assertEqual(approval.mode(folder), "review")

    def test_start_a_blank_map(self):
        status, body = self.call("/new", {"pack": "general", "name": ""})
        self.assertEqual(status, 200)
        self.assertIn("What would you like to map?", body)
        self.assertTrue((self.root / "catalog/board.yaml").is_file())
        folder = next(p for p in self.root.iterdir() if p.name.startswith("board-"))
        self.assertEqual(self.call(f"/c/{folder.name}/map")[0], 200)
        self.assertIn("Web research", self.call(f"/c/{folder.name}")[1])
        self.assertEqual(json.loads(self.call(f"/c/{folder.name}/cms.json")[1])["items"], [])
        self.assertEqual(self.call(f"/c/{folder.name}/act", {"do": "mode", "to": "auto"})[0], 403)   # no X-Graphboard header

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
          {"type": "tool_use", "name": "Bash", "input": {"command": "graphboard.py edit . --dry-run <<EOF"}}]}},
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
        urllib.request.urlopen(send({"X-Graphboard": "1"}))
        for _ in range(50):
            log = json.loads(self.call("/c/acme/chat/log?after=0")[1])
            if not log["busy"] and any(e["who"] == "cost" for e in log["entries"]):
                break
            time.sleep(0.1)
        self.assertEqual([e["who"] for e in log["entries"]], ["you", "claude", "tool", "cost"])
        self.assertEqual(log["entries"][2]["text"], "checked changes (dry run)")
        self.assertEqual((self.root / "acme/.graphboard/session").read_text(), "s-1")
        ran = (self.root / "acme/ran.txt").read_text()
        self.assertTrue(ran.startswith(str(self.root / "acme")) and "WebFetch" in ran)
        self.assertEqual(self.call("/c/acme/chat")[0], 200)

    def test_refuses_other_sites(self):
        self.assertEqual(self.call("/new", {"name": "x"}, {"Origin": "http://evil.example"})[0], 403)
        self.assertEqual(self.call("/", headers={"Host": "evil.example"})[0], 403)


class ReshapeTest(unittest.TestCase):
    """Rename, merge and retype."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(self.tmp.name, "Shop", pack="general")
        note = graphboard.save_note(self.folder, "The laser is in the shed.\nThe cutter is in the garage.\nPriya uses both.")
        self.note = self.folder / "notes" / note.name
        q = lambda n, words: f'stated | notes/{note.name}:L{n} | "{words}"'
        self.laser, self.cutter, self.priya = (q(3, "The laser is in the shed"), q(4, "The cutter is in the garage"),
                                               q(5, "Priya uses both"))
        item = lambda name, type_, line, **more: {"set": name, "type": type_, "evidence": [line], **more}
        self.edit({"define_type": "machine"}, {"define_type": "person"}, {"define_type": "place"},
                  {"define_relation": "uses", "labels": ["Uses", "Used by"], "affects": "source"},
                  item("shed", "place", self.laser), item("garage", "place", self.cutter),
                  item("laser", "machine", self.laser, title="The laser", partOf="shed", watts=40, tags=["red"],
                       needs="cutter", status="broken", colour="blue", proof={"status": self.laser, "colour": self.laser}),
                  item("cutter", "machine", self.cutter, title="Cutter", partOf="garage", watts="40", tags=["big"],
                       status="working"),
                  item("priya", "person", self.priya, uses=["laser", "cutter"]),
                  item("bench", "place", self.priya, needs="laser", derive={"power": "@laser.watts * 2"},
                       requires={"watts": {"min": "@laser.watts"}, "that": ["sum(@<uses.watts) < @laser.watts + 100"]}),
                  {"ask": "Who services it?", "about": "laser"})
        self.edit({"set": "priya", "uses": ["cutter"]})                       # leaves a history that names the laser
        self.edit({"set": "priya", "uses": ["laser", "cutter"]})

    def edit(self, *changes):
        done, new, _ = graphboard.edit_map(self.folder, list(changes))
        self.assertEqual(new, [])
        return done

    def items(self):
        data = graphboard.build(self.folder)
        self.assertEqual(data["problems"], [])
        return {i["id"]: i for i in data["items"]}

    def asked(self, about):
        return [q for a, q in graphboard.build(self.folder)["questions"] if a == about]

    def written(self, name):
        doc = yaml.safe_load((self.folder / "board.yaml").read_text())
        return next(g[name] for g in doc["items"].values() if name in g)

    def test_rename_takes_every_reference_with_it_and_keeps_the_old_name(self):
        note = self.note.read_bytes()
        self.edit({"rename": "laser", "to": "co2-laser", "title": "CO2 laser"})
        items = self.items()
        self.assertNotIn("laser", items)
        self.assertEqual((items["priya"]["rel"]["uses"], items["bench"]["rel"]["needs"]), (["co2-laser", "cutter"], ["co2-laser"]))
        self.assertEqual(items["priya"]["was"][0]["value"], "co2-laser")
        self.assertEqual(self.asked("co2-laser"), ["Who services it?"])
        self.assertEqual(items["bench"]["fields"]["power"], "80")
        self.assertEqual(items["bench"]["requires"], {"watts": {"min": "@co2-laser.watts"},
                                                      "that": ["sum(@<uses.watts) < @co2-laser.watts + 100"]})
        self.assertEqual((items["co2-laser"]["title"], items["co2-laser"]["values"]["aliases"]),
                         ("CO2 laser", ["laser", "The laser"]))
        self.assertIn("co2-laser", [i["id"] for i in graphboard.find(self.folder, "the laser")])
        self.assertEqual(self.note.read_bytes(), note)
        self.edit({"rename": "co2-laser", "to": "laser"})                     # back: a name in use is not an old one
        self.assertEqual(self.items()["laser"]["values"]["aliases"], ["The laser", "co2-laser"])
        self.edit({"rename": "laser", "title": "Big laser"})                  # the title alone
        self.assertEqual(self.items()["laser"]["values"]["aliases"], ["The laser", "co2-laser", "CO2 laser"])

    def test_merge_combines_two_items_into_one_without_losing_or_inventing_anything(self):
        note = self.note.read_bytes()
        self.edit({"set": "cutter", "needs": "laser"})
        before = set(self.items())
        self.edit({"merge": "laser", "into": "cutter"})
        items = self.items()
        self.assertEqual(set(items), before - {"laser"})
        raw = self.written("cutter")
        self.assertEqual(raw["evidence"], [self.cutter, self.laser])
        # The kept item's value stays plain; what differs is history and a question, never two values.
        self.assertEqual((raw["status"], raw["partOf"], raw["colour"], raw["watts"], raw["tags"]),
                         ("working", "garage", "blue", "40", ["big", "red"]))
        self.assertEqual(raw["proof"], {"colour": self.laser})
        past = {(w["property"], str(w["value"])): w for w in raw["was"]}
        self.assertEqual(past["status", "broken"]["because"], [self.laser])
        self.assertIn(("partOf", "shed"), past)
        asked = self.asked("cutter")
        self.assertIn("Who services it?", asked)
        self.assertTrue(any("status" in q and "broken" in q and "working" in q for q in asked), asked)
        self.assertTrue(any("partOf" in q and "shed" in q for q in asked), asked)
        self.assertFalse(any("watts" in q or "tags" in q for q in asked), asked)
        # No self-links, in either direction; both are on record.
        self.assertNotIn("needs", items["cutter"]["rel"])
        self.assertEqual(sorted(str(w["value"]) for w in raw["was"] if w["property"] == "link"),
                         ["cutter needs laser", "laser needs cutter"])
        self.assertEqual((items["priya"]["rel"]["uses"], items["bench"]["rel"]["needs"]), (["cutter"], ["cutter"]))
        self.assertEqual(items["priya"]["was"][0]["value"], "cutter")
        self.assertEqual(items["bench"]["requires"]["watts"], {"min": "@cutter.watts"})
        self.assertEqual(items["cutter"]["values"]["aliases"], ["laser", "The laser"])
        self.assertEqual(self.note.read_bytes(), note)

    def test_merging_items_of_two_types_and_a_derived_value_keeps_the_target(self):
        self.edit({"set": "bench", "derive": None}, {"set": "shed", "power": 5}, {"set": "bench", "derive": {"power": "1 + 1"}})
        self.edit({"merge": "bench", "into": "shed"})
        raw = self.written("shed")
        self.assertEqual((self.items()["shed"]["type"], raw["power"]), ("place", 5))
        self.assertNotIn("derive", raw)
        self.assertTrue(any(w["property"] == "derive power" and w["value"] == "1 + 1" for w in raw["was"]))
        self.edit({"merge": "priya", "into": "garage"})
        self.assertTrue(any((w["property"], w["value"]) == ("type", "person") for w in self.written("garage")["was"]))
        self.assertTrue(any("type" in q and "person" in q for q in self.asked("garage")))

    def test_retype_and_renaming_types_and_relations(self):
        self.edit({"retype": "bench", "type": "machine", "add_evidence": [self.priya]})
        bench = self.items()["bench"]
        self.assertEqual((bench["type"], bench["was"][-1]["property"], bench["was"][-1]["value"]), ("machine", "type", "place"))
        self.edit({"rename_type": "machine", "to": "equipment"})
        self.assertEqual({i["type"] for i in self.items().values()}, {"equipment", "place", "person"})
        self.assertNotIn("machine", graphboard.build(self.folder)["style"]["types"])
        self.assertEqual(self.items()["bench"]["was"][-1]["value"], "place")
        self.edit({"rename_relation": "uses", "to": "operates"})
        items, data = self.items(), graphboard.build(self.folder)
        self.assertEqual((items["priya"]["rel"], data["affects"]["operates"], data["style"]["relations"]["operates"]),
                         ({"operates": ["laser", "cutter"]}, "source", ["Uses", "Used by"]))
        self.assertEqual(items["priya"]["was"][0]["property"], "operates")
        self.assertEqual(items["bench"]["requires"]["that"], ["sum(@<operates.watts) < @laser.watts + 100"])

    def test_a_type_name_freed_in_the_same_edit_takes_no_items_with_it(self):
        self.edit({"define_type": "thing"}, {"set": "gadget", "type": "thing", "evidence": [self.priya]})
        done = self.edit({"retype": "gadget", "type": "machine"}, {"drop_type": "thing"}, {"rename_type": "person", "to": "thing"})
        self.assertEqual((len(done), self.items()["priya"]["type"], self.items()["gadget"]["type"]), (3, "thing", "machine"))

    def test_a_reshape_that_cannot_be_done_writes_nothing(self):
        saved = (self.folder / "board.yaml").read_text()
        for bad in ({"rename": "nobody", "to": "x"}, {"rename": "laser", "to": "cutter"}, {"rename": "laser", "to": "Two words"},
                    {"rename": "laser"}, {"merge": "laser", "into": "laser"}, {"merge": "laser", "into": "nobody"},
                    {"merge": "laser", "into": "cutter", "x": 1}, {"retype": "laser", "type": "unheard"},
                    {"retype": "laser", "type": "machine"}, {"rename_type": "slot", "to": "gap"},
                    {"rename_type": "machine", "to": "place"}, {"rename_relation": "needs", "to": "wants"},
                    {"rename_relation": "uses", "to": "status"}, {"rename_relation": "uses", "to": "needs"}):
            try:
                self.assertNotEqual(graphboard.edit_map(self.folder, [{"set": "shed", "size": 1}, dict(bad)])[1], [], bad)
            except ValueError as error:
                self.assertNotIn("not a change I know", str(error))
            self.assertEqual((self.folder / "board.yaml").read_text(), saved, bad)

    def test_a_source_that_changed_since_does_not_block_a_rename(self):
        self.note.write_text(self.note.read_text().replace("The laser is in the shed", "gone"))
        done, new, after = graphboard.edit_map(self.folder, [{"rename": "laser", "to": "co2-laser"}])
        self.assertEqual(new, [])
        self.assertTrue(any(p.startswith("co2-laser: quote not found") for p in after["problems"]))

    def test_reshaping_waits_for_the_user_and_can_be_undone(self):
        import approval
        saved = (self.folder / "board.yaml").read_text()
        changes = [{"retype": "bench", "type": "machine"}, {"rename": "shed", "to": "hut"}, {"merge": "laser", "into": "cutter"},
                   {"rename_type": "person", "to": "human"}, {"rename_relation": "uses", "to": "operates"}]
        self.assertEqual([approval.kind(self.folder, c, {}) for c in changes], ["change"] * 3 + ["ontology"] * 2)
        for setting in ("add", "review"):
            out = approval.submit(self.folder, [dict(c) for c in changes], setting=setting)
            self.assertEqual(((self.folder / "board.yaml").read_text(), len(approval.queue(self.folder))), (saved, 5), out)
            approval.decide(self.folder, "all", False)
        approval.submit(self.folder, [{"ask": "same?", "merge": "laser", "into": "cutter"}], setting="add")    # no way round it
        self.assertIn("laser", self.items())
        (self.folder / "board.yaml").write_text(saved)
        approval.submit(self.folder, [dict(c) for c in changes], setting="auto")
        self.assertEqual(sorted(self.items()), ["bench", "cutter", "garage", "hut", "priya"])
        approval.undo(self.folder)
        self.assertEqual((self.folder / "board.yaml").read_text(), saved)

    def test_what_waits_follows_a_rename_or_merge_and_goes_back_on_undo(self):
        import approval
        held = lambda *c: approval.submit(self.folder, list(c), setting="review")
        held({"merge": "laser", "into": "cutter"})
        held({"set": "laser", "type": "machine", "title": "Old laser", "evidence": [self.priya], "colour": "green"})
        held({"set": "priya", "needs": "laser"})
        held({"ask": "Is it insured?", "about": "laser"})
        approval.keep_queue(self.folder, [*approval.queue(self.folder), {"id": 5, "kind": "change", "change": {"drop": "laser"}}])
        before = approval.queue(self.folder)
        approval.decide(self.folder, 1, True)
        after = [e["change"] for e in approval.queue(self.folder)]
        self.assertEqual(after, [{"set": "cutter", "add_evidence": [self.priya], "colour": "green"},
                                 {"set": "priya", "needs": "cutter"}, {"ask": "Is it insured?", "about": "cutter"},
                                 {"drop": "laser"}])               # a drop never moves onto what was merged into
        self.assertIn("laser", approval.queue(self.folder)[0]["why"])
        approval.undo(self.folder)
        self.assertEqual(approval.queue(self.folder), before[1:])
        # Approved together, a change made before the rename was approved lands on the new name.
        approval.keep_queue(self.folder, [])
        held({"rename": "laser", "to": "co2-laser"})
        held({"set": "laser", "type": "machine", "add_evidence": [self.priya], "speed": 3})
        approval.decide(self.folder, "all", True)
        self.assertEqual((self.items()["co2-laser"]["fields"]["speed"], approval.queue(self.folder)), ("3", []))
        self.assertNotIn("laser", self.items())

    def test_old_names_are_used_when_remembering_and_when_asking_same_or_new(self):
        import approval
        import same
        self.edit({"set": "laser", "description": "long " * 80})              # more than same-or-new is told about an item
        self.edit({"rename": "laser", "to": "co2-thing", "title": "Thing"}, {"rename_type": "machine", "to": "equipment"},
                  {"rename_relation": "uses", "to": "operates"})
        line = "recalled | model | a test"
        with unittest.mock.patch.object(approval, "mode", lambda folder: "auto"):
            say = lambda *a, **k: " ".join(approval.remember(self.folder, *a, **k))
            self.assertIn("co2-thing", say("laser", "equipment", line))
            self.assertIn("co2-thing", say("The laser", "equipment", line))
            self.assertIn("equipment", say("drill", "machine", line))
            self.assertIn("operates", say("priya", "person", line, link="uses", to="shed"))
            self.assertEqual(sorted(self.items()), ["bench", "co2-thing", "cutter", "garage", "priya", "shed"])
            self.assertIn("saved", say("dust-bag", "equipment", line, part_of="laser"))
        self.assertEqual(self.items()["dust-bag"]["rel"]["partOf"], ["co2-thing"])
        data = graphboard.build(self.folder)
        described = [approval.described(i["id"], {}, data) for i in data["items"]]
        asked = same.likeliest({"title": "the laser", "type": "other"}, described)
        self.assertEqual(asked[0]["name"], "co2-thing")
        self.assertIn("The laser", asked[0]["known"][:80])

    def test_the_screen_renames_retypes_and_merges(self):
        import approval
        import cms
        act = lambda **body: cms.act(self.folder, body)
        self.assertEqual(act(do="rename", item="laser", to="CO2 Laser"), "co2-laser")
        self.assertEqual(self.items()["co2-laser"]["title"], "CO2 Laser")
        self.assertEqual(act(do="retype", item="co2-laser", to="place"), "co2-laser")
        self.assertEqual(act(do="merge", item="co2-laser", to="cutter"), "cutter")
        self.assertNotIn("co2-laser", self.items())
        for bad in ({"do": "merge", "item": "cutter", "to": "nobody"}, {"do": "rename", "item": "cutter", "to": " "}):
            with self.assertRaises(ValueError):
                cms.act(self.folder, bad)
        approval.undo(self.folder)
        self.assertIn("co2-laser", self.items())


class PluginManifestTest(unittest.TestCase):
    def test_manifest_hooks_and_launcher(self):
        here = Path(__file__).resolve().parent
        manifest = json.loads((here / ".claude-plugin" / "plugin.json").read_text())
        hooks = json.loads((here / "hooks" / "hooks.json").read_text())["hooks"]
        self.assertEqual(manifest["name"], "graphboard")
        self.assertIn("Apache License", (here / "LICENSE").read_text()[:200])
        self.assertEqual(manifest["license"], "Apache-2.0")
        self.assertTrue((here / manifest["skills"]).is_dir())
        self.assertEqual(set(hooks), {"SessionStart", "UserPromptSubmit"})
        commands = [manifest["mcpServers"]["memory"]["command"]] + [h["command"] for v in hooks.values() for g in v for h in g["hooks"]]
        for command in commands:
            self.assertIn("${CLAUDE_PLUGIN_ROOT}/scripts/plugin.sh", command)
        self.assertTrue(os.access(here / "scripts" / "plugin.sh", os.X_OK))

    def test_launcher_makes_the_memory_board(self):
        here = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory() as root:
            done = subprocess.run([str(here / "scripts" / "plugin.sh"), "hook", "session"], capture_output=True, text=True, timeout=120,
                                  env={**os.environ, "GRAPHBOARD_ROOT": root})
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn("Long-term memory: 0 items", done.stdout)
            self.assertTrue((Path(root) / "memory" / "client.yaml").is_file())


class BeliefTest(unittest.TestCase):
    """The memory pack's hypothesis type: a status, a confidence, a date, and 'supported' needs a source or a test."""

    def test_seed_beliefs_are_clean(self):
        board = Path(__file__).resolve().parent / "examples" / "concepts"
        with tempfile.TemporaryDirectory() as d:
            # The board names Cascode's checkout as it sits on the owner's machine; elsewhere use the one on the path.
            named = Path((yaml.safe_load((board / "client.yaml").read_text())["sources"]["cascode"])).expanduser()
            if not named.is_dir():
                try:
                    import cascode
                except ImportError:
                    self.skipTest("no Cascode checkout: set CASCODE for ./test.sh")
                copy = Path(d) / "concepts"
                shutil.copytree(board, copy, ignore=shutil.ignore_patterns(".graphboard"))
                settings = yaml.safe_load((copy / "client.yaml").read_text())
                settings["sources"]["cascode"] = str(Path(cascode.__file__).resolve().parent.parent)
                (copy / "client.yaml").write_text(yaml.safe_dump(settings, sort_keys=False))
                board = copy
            data = graphboard.build(board)
        self.assertEqual(data["problems"], [])
        self.assertEqual(data["gaps"], [])
        self.assertEqual({i["fields"]["status"] for i in data["items"] if i["type"] == "hypothesis"}, {"supported"})

    def test_gaps_name_what_a_belief_lacks(self):
        with tempfile.TemporaryDirectory() as d:
            folder = graphboard.new_client(d, "Beliefs", pack="memory")
            recalled = "recalled | model | I think so"
            graphboard.edit_map(folder, [
                {"set": "h1", "type": "hypothesis", "title": "H1", "status": "supported", "confidence": 0.8, "date": "2026-12-10", "evidence": [recalled]},
                {"set": "h2", "type": "hypothesis", "title": "H2", "status": "maybe", "evidence": [recalled]},
                {"set": "h3", "type": "hypothesis", "title": "H3", "status": "superseded", "confidence": 0.2, "date": "2026-12-10", "evidence": [recalled]}])
            said = " ".join(t for _, t in graphboard.build(folder)["gaps"])
            self.assertIn("recalled only", said)
            self.assertIn("status should be one of", said)
            self.assertIn("confidence should be a number", said)
            self.assertIn("nothing supersedes it", said)
            graphboard.edit_map(folder, [
                {"set": "result", "type": "fact", "title": "A test result", "tests": "h1", "evidence": [recalled]},
                {"set": "h4", "type": "hypothesis", "title": "H4", "status": "proposed", "confidence": 0.5, "date": "2026-12-10", "supersedes": "h3", "evidence": [recalled]}])
            said = " ".join(t for i, t in graphboard.build(folder)["gaps"] if i in ("h1", "h3"))
            self.assertEqual(said, "")


class WithoutCascodeTest(unittest.TestCase):
    """graphboard runs without Cascode; only fitting calibration lines needs it, and says so."""

    def test_modules_import_and_calibration_names_cascode(self):
        import subprocess
        here = Path(__file__).resolve().parent
        code = ("import sys; sys.modules['cascode'] = None\n"
                "import calibrate, same, approval, extract, graphboard, agent, mcp_server\n"
                "try:\n    calibrate.needed()\nexcept ImportError as e:\n    print(e)\n"
                "else:\n    raise SystemExit('calibration ran without Cascode')\n")
        done = subprocess.run([sys.executable, "-c", code], cwd=here, env={"PATH": os.environ.get("PATH", ""), "PYTHONPATH": str(here)},
                              capture_output=True, text=True, timeout=120)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("Cascode", done.stdout)
        self.assertIn("PYTHONPATH", done.stdout)


if __name__ == "__main__":
    unittest.main()

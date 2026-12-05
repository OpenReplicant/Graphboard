import asyncio, contextlib, http.server, io, unittest.mock, json, os, re, shutil, sys, time, tempfile, threading, unittest, urllib.error, urllib.parse, urllib.request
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
        own = yaml.safe_load((pack["folder"] / "pack.yaml").read_text())["types"]
        self.assertEqual({t["term"] for t in own.values()} - terms, set())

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
        core = yaml.safe_load((HERE / "core.yaml").read_text())   # what every map has is the core's to name
        words = (set(pack["types"]) | set(pack["relations"])) - set(core["types"]) - set(core["relations"])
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
            core = yaml.safe_load((HERE / "core.yaml").read_text())["types"]
            self.assertEqual((sorted(set(pack["types"]) - set(core)), pack["gaps"]([])), (["cat", "dog"], []))
            self.assertIn("fills", pack["relations"])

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
                good = await call("edit", changes=[{"set": "a", "type": "slot", "evidence": [self.q(3, "The shop needs the till")]},
                                                   {"set": "b", "type": "slot", "evidence": ["recalled | model | a guess"]}])
                outside = await call("read", path="../catalog/map.yaml")
                found = await call("catalog_find", words="vocabularies")
                (self.folder / "material/theirs.txt").write_text("x")
                private = await call("catalog_add", changes=[])
                return bad, good, outside, found, private
        bad, good, outside, found, private = asyncio.run(run())
        self.assertIn("quote not found", bad[1])
        self.assertIn("saved: added slot a", good[1])
        self.assertIn("waiting for the user", good[1])
        self.assertEqual([i["id"] for i in mapkit.build(self.folder)["items"]], ["a"])
        self.assertTrue(outside[0] and "no file" in outside[1], outside)
        self.assertIn("ontology-sources", found[1])
        self.assertTrue(private[0] and "private" in private[1], private)

    def test_the_seed_catalog_is_clean(self):
        self.assertEqual(mapkit.build(HERE / "catalogs/seed")["problems"], [])


class SlotTest(unittest.TestCase):
    def verdicts(self, folder, slot):
        import compat
        return {c["id"]: c["verdict"] for c in compat.candidates(folder, slot)}

    def test_the_gear_example_is_judged_from_its_requirements(self):
        import compat
        folder = HERE / "examples/gears"
        self.assertEqual(mapkit.build(folder)["problems"], [])
        self.assertEqual(self.verdicts(folder, "driven-gear"), {"gear-a": "fits", "gear-b": "fails", "gear-c": "fails", "gear-d": "unknown"})
        found = {c["id"]: c for c in compat.candidates(folder, "driven-gear")}
        self.assertIn("module", found["gear-b"]["failures"][0])
        self.assertTrue(any("does not hold" in f for f in found["gear-c"]["failures"]))
        data = mapkit.build(folder)
        items = {i["id"]: i for i in data["items"]}
        self.assertEqual((items["mesh"]["values"]["centre_distance"], compat.connections(items)[0]["verdict"]), (54, "fits"))
        self.assertEqual(found["gear-d"]["unknowns"], ["pressure_angle"])

    def test_requirements_follow_the_connected_part_and_need_sources(self):
        import compat
        with tempfile.TemporaryDirectory() as d:
            folder = mapkit.new_client(d, "x", pack="general")
            item = lambda name, **more: {"set": name, "type": "option", "evidence": ["recalled | model | test"], **more}
            self.assertEqual(mapkit.edit_map(folder, [
                item("shaft"), {**item("hole", requires={"bore": {"equals": "@shaft.size"}, "tags": {"has": ["a", "b"]}}), "type": "slot"},
                item("part", fills="hole", bore=8, tags=["a", "b", "c"])])[1], [])
            self.assertEqual(compat.candidates(folder, "hole")[0]["unknowns"], ["shaft's size"])
            mapkit.edit_map(folder, [{"set": "shaft", "size": 8}])
            found = compat.candidates(folder, "hole")[0]
            self.assertEqual((found["verdict"], found["unsourced"]), ("fits", ["bore", "tags"]))
            self.assertNotEqual(mapkit.edit_map(folder, [{"set": "hole", "requires": {"bore": {"near": 8}}}])[1], [])
            self.assertNotEqual(mapkit.edit_map(folder, [{"set": "part", "proof": {"bore": 'stated | notes/none.md:L1 | "8"'}}])[1], [])


class CoreTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = mapkit.new_client(self.tmp.name, "x", pack="general")

    def item(self, name, type_="option", **more):
        return {"set": name, "type": type_, "evidence": ["recalled | model | test"], **more}

    def items(self):
        return {i["id"]: i for i in mapkit.build(self.folder)["items"]}

    def test_expressions_do_arithmetic_and_nothing_else(self):
        import expr
        self.assertEqual(expr.evaluate("sqrt(a * a) + max(1, @b.c)", lambda kind, name, prop: 3 if prop == "a" else 5), 8)
        for bad in ("__import__('os')", "a.b", "[x for x in a]", "open('f')", "lambda: 1", "a ** 999", "((((9 ** 12) ** 12) ** 12) ** 12) ** 12", "'x' * 9", "1/0"):
            with self.assertRaises(ValueError, msg=bad):
                expr.evaluate(bad, lambda *a: 2)

    def test_values_derive_roll_up_and_say_what_is_missing(self):
        part = lambda name, **more: self.item(name, partOf="box", **more)
        self.assertEqual(mapkit.edit_map(self.folder, [
            self.item("box", derive={"mass": "sum(@<partOf.mass)", "double": "mass * 2"}), part("a", mass=2), part("b")])[1], [])
        self.assertNotIn("mass", self.items()["box"]["values"])
        self.assertTrue(any("b's mass" in text for _, text in mapkit.build(self.folder)["gaps"]))
        mapkit.edit_map(self.folder, [{"set": "b", "mass": 3.5}])
        self.assertEqual((self.items()["box"]["values"]["mass"], self.items()["box"]["fields"]["double"]), (5.5, "11"))
        for bad in ([{"set": "box", "mass": 1}], [{"set": "a", "derive": {"x": "y"}, "y": None}, {"set": "b", "derive": {"p": "q", "q": "p"}}],
                    [{"set": "b", "derive": {"z": "import os"}}]):
            self.assertNotEqual(mapkit.edit_map(self.folder, bad)[1], [], bad)

    def test_connections_are_judged_and_carry_change_both_ways(self):
        import compat, graph
        port = lambda name, of, volts: self.item(name, "port", portOf=of, volts=volts, requires={"volts": "@self.volts"})
        mapkit.edit_map(self.folder, [self.item("psu"), self.item("lamp"), port("out", "psu", 12), port("in", "lamp", 5),
                                      self.item("wire", "connection", joins=["out", "in"])])
        judged = compat.connections(self.items())[0]
        self.assertEqual(judged["verdict"], "fails")
        self.assertTrue(any("Wire".lower() in text.lower() and "fails" in text for _, text in mapkit.build(self.folder)["gaps"]))
        self.assertIn("lamp", [i["id"] for i, _, _ in graph.impact(self.folder, "psu")[0]])
        mapkit.edit_map(self.folder, [{"set": "in", "volts": 12}])
        self.assertEqual(compat.connections(self.items())[0]["verdict"], "fits")

    def test_rollup_sums_a_branch(self):
        import graph
        mapkit.edit_map(self.folder, [self.item("shop"), self.item("grid"), self.item("till", partOf="shop", needs="grid"),
                                      self.item("drawer", partOf="till")])
        text = graph.rollup(self.folder, "shop")
        self.assertIn("holds: 2 option", text)
        self.assertIn("points out by needs: grid", text)
        self.assertIn("1 parts not opened", text)
        self.assertNotIn("drawer (", text)

    def test_a_pack_tool_runs_through_the_checks(self):
        import modules
        folder = mapkit.new_client(self.tmp.name, "code", pack="software")
        (folder / "material/code").mkdir()
        (folder / "material/code/a.py").write_text("x = 1\n")
        self.assertIn("python (encoder)", modules.listing(folder))
        self.assertIn("saved: added module a-py", modules.run(folder, "python"))
        with self.assertRaises(ValueError):
            modules.run(folder, "nothing")


class ExperienceTest(unittest.TestCase):
    """A made-up world: a thing seen at (right, forward), turning, and picking up a named item."""

    def setUp(self):
        import json
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = mapkit.new_client(self.tmp.name, "w", pack="experience")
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
        self.assertIn("act-turn", {i["id"] for i in mapkit.build(self.folder)["items"]})
        modules.run(self.folder, "learn")
        self.assertEqual([i for i in mapkit.build(self.folder)["items"] if i["type"] == "rule"], [])
        self.assertTrue((self.folder / ".mapkit/queue.json").is_file())
        approval.decide(self.folder, "all", True)
        data = mapkit.build(self.folder)
        titles = [i["title"] for i in data["items"] if i["type"] == "rule"]
        self.assertEqual(data["problems"], [])
        for wanted in ("turn: objects.forward takes minus right", "turn: objects.right takes forward", "take: bag gains its item"):
            self.assertIn(wanted, titles)
        score = modules.run(self.folder, "score")
        self.assertRegex(score, r"changes foreseen +rules (\d+)/\1 ")
        self.assertIn("nothing changes 0/", score)
        self.assertNotIn("waiting", modules.run(self.folder, "learn"))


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
        self.folder = mapkit.new_client(self.tmp.name, "x", pack="general")
        item = lambda name, type_, **more: {"set": name, "type": type_, "evidence": ["recalled | model | test"], **more}
        self.assertEqual(mapkit.edit_map(self.folder, [
            item("motor", "option"), item("speed", "parameter", paramOf="motor", default=100, min=10, max=200),
            item("load", "option", derive={"power": "@speed.value * 2"})])[1], [])

    def items(self):
        return {i["id"]: i for i in mapkit.build(self.folder)["items"]}

    def test_a_knob_has_a_default_a_range_and_feeds_what_derives_from_it(self):
        self.assertEqual((self.items()["speed"]["knob"]["verdict"], self.items()["load"]["values"]["power"]), ("fits", 200))
        mapkit.edit_map(self.folder, [{"set": "speed", "value": 500}])
        self.assertTrue(any("over the max" in text for _, text in mapkit.build(self.folder)["gaps"]))

    def test_the_screen_tunes_a_knob_within_its_range_and_cites_the_choice(self):
        import cms
        with self.assertRaises(ValueError):
            cms.act(self.folder, {"do": "tune", "item": "speed", "value": "5000"})
        cms.act(self.folder, {"do": "tune", "item": "speed", "value": "150"})
        speed = self.items()["speed"]
        self.assertEqual((speed["values"]["value"], speed["proof"]["value"]["status"], self.items()["load"]["values"]["power"]), (150, "found", 300))
        cms.act(self.folder, {"do": "tune", "item": "speed", "value": ""})
        self.assertNotIn("value", self.items()["speed"]["values"])
        self.assertEqual(mapkit.build(self.folder)["problems"], [])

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
        effort = {i["id"]: i for i in mapkit.build(own)["items"]}["claude-effort"]
        self.assertEqual((effort["values"]["value"], effort["proof"]["value"]["status"]), ("low", "found"))


class LocalInstanceTest(unittest.TestCase):
    def setUp(self):
        import local
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "mind-root"
        self.folder = local.create(self.root, "lmstudio/tiny")
        self.cfg = local.config(self.root)

    def test_a_new_instance_is_blank(self):
        self.assertEqual((mapkit.build(self.folder)["items"], mapkit.build(self.folder)["problems"]), ([], []))
        self.assertIsNone(__import__("local").config(Path(self.tmp.name)))

    def test_no_login_or_foreign_setting_reaches_a_local_model(self):
        import local
        env = local.environment(self.root, self.cfg, {"PATH": "p", "ANTHROPIC_API_KEY": "real", "CLAUDE_CODE_OAUTH_TOKEN": "real",
                                                       "CLAUDECODE": "1", "AWS_BEARER_TOKEN_BEDROCK": "real"})
        self.assertNotIn("real", env.values())
        self.assertEqual((env["ANTHROPIC_AUTH_TOKEN"], env["ANTHROPIC_DEFAULT_HAIKU_MODEL"], env["PATH"]), ("mapkit-local", "lmstudio/tiny", "p"))
        self.assertTrue(env["CLAUDE_CONFIG_DIR"].startswith(str(self.root.resolve())))
        args = local.chat_command(self.folder, "claude", "hello", self.cfg)
        self.assertEqual(args[args.index("--tools") + 1], "")
        self.assertIn("--system-prompt", args)

    def test_small_models_get_ready_evidence_and_a_bare_line_reference_waits(self):
        import approval, local
        note = mapkit.save_note(self.folder, "My workshop has a laser.", "the user").relative_to(self.folder).as_posix()
        sent = local.prompt(self.folder, "My workshop has a laser.", note)
        self.assertIn(f'stated | {note}:L3 | "My workshop has a laser."', sent)
        out = approval.submit(self.folder, [{"set": "laser", "type": "option", "evidence": [f"stated | {note}:L3"]}])
        self.assertIn("waiting", out[0])
        self.assertIn("My workshop has a laser.", approval.queue(self.folder)[0]["change"]["evidence"][0])
        refused = approval.submit(self.folder, [{"set": "saw", "type": "option"}])
        self.assertIn("evidence is written", " ".join(refused))
        self.assertFalse(mapkit.web_allowed(self.folder))

    def test_items_may_wait_on_a_waiting_type_and_nothing_queues_twice(self):
        import approval
        note = mapkit.save_note(self.folder, "My workshop has a laser.", "the user").relative_to(self.folder).as_posix()
        define = {"define_type": "machine", "note": "does work"}
        item = {"set": "laser", "type": "machine", "evidence": [f'stated | {note}:L3 | "has a laser"']}
        approval.submit(self.folder, [dict(define)])
        self.assertIn("waiting", " ".join(approval.submit(self.folder, [dict(item)])))
        self.assertIn("already waiting", approval.submit(self.folder, [dict(define)])[0])
        self.assertEqual(len(approval.queue(self.folder)), 2)
        self.assertEqual(approval.decide(self.folder, "all", True), 2)
        self.assertEqual([i["id"] for i in mapkit.build(self.folder)["items"]], ["laser"])

    def test_memory_comes_with_each_message_and_circles_are_cut(self):
        import chat, local
        note = mapkit.save_note(self.folder, "hi", "the user").relative_to(self.folder).as_posix()
        sent = local.prompt(self.folder, "hi", note, [{"who": "you", "text": "my name is Sam"}])
        self.assertIn("them: my name is Sam", sent)
        self.assertIn("Items in the map (0)", sent)
        self.assertIn("mcp__mapkit__overview", local.chat_command(self.folder, "claude", sent, self.cfg))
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
        mapkit.edit_map(self.folder, [{"define_type": "tool"}, {"set": "shop", "type": "tool", "evidence": line},
                                      {"set": "shed", "type": "tool", "evidence": line},
                                      {"set": "saw", "type": "tool", "partOf": "shop", "colour": "red", "status": "ok", "evidence": line}])
        def change(**k):
            self.assertEqual(mapkit.edit_map(self.folder, [{"set": "saw", **k}])[1], [])
            return {i["id"]: i for i in mapkit.build(self.folder)["items"]}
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
        before = (self.folder / "map.yaml").read_text()
        _, problems, _ = mapkit.edit_map(self.folder, [{"set": "saw", "status": "gone"}, {"set": "x", "type": "tool", "partOf": "nowhere"}])
        self.assertTrue(problems)                                # many changes at once pass the same checks
        self.assertEqual((self.folder / "map.yaml").read_text(), before)
        with self.assertRaises(ValueError):
            mapkit.edit_map(self.folder, [{"set": "saw", "was": []}])
        self.assertIn("was (status", graph.context(self.folder, "saw"))
        change(status="x", colour="blue", add_evidence=line)
        self.assertNotIn("&id", (self.folder / "map.yaml").read_text())      # a file people can read

    def test_links_add_up_and_instead_ends_one(self):
        import approval
        line = ["recalled | model | a test"]
        mapkit.edit_map(self.folder, [{"define_type": "thing"}, {"define_relation": "ownedBy"},
                                      *[{"set": n, "type": "thing", "evidence": line} for n in ("a", "b", "bike", "priya", "marta")]])
        say = lambda **k: approval.remember(self.folder, "bike", "thing", line[0], **k)
        with unittest.mock.patch.object(approval, "mode", lambda folder: "auto"):
            say(needs="a"); say(needs="b"); say(link="ownedBy", to="priya")
            say(link="ownedBy", to="marta", instead="priya")
        bike = next(i for i in mapkit.build(self.folder)["items"] if i["id"] == "bike")
        self.assertEqual((bike["rel"]["needs"], bike["rel"]["ownedBy"]), (["a", "b"], ["marta"]))
        self.assertEqual([(w["property"], w["value"]) for w in bike["was"]], [("ownedBy", "priya")])
        self.assertIn("no ownedBy link", approval.remember(self.folder, "bike", "thing", line[0], link="ownedBy", to="a", instead="b")[0])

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
            config = self.folder.parent / "mapkit.yaml"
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
                        "ownedBy" in mapkit.build(self.folder)["style"]["relations"])
        self.assertIn("there is ownedBy", say("box", "thing", line, link="owned-by", to="priya"))
        types, links, _ = mapkit.everyday(mapkit.build(self.folder))
        self.assertNotIn("parameter", types)
        self.assertNotIn("joins", links)
        self.assertNotIn("parameter", local.memory(self.folder).split("Items in")[0])

    def test_remember_is_one_flat_call_per_thing(self):
        import approval
        note = mapkit.save_note(self.folder, "My workshop has a laser.", "the user").relative_to(self.folder).as_posix()
        line = f'stated | {note}:L3 | "My workshop has a laser."'
        self.assertIn("waiting", " ".join(approval.remember(self.folder, "Workshop", "place", line)))
        self.assertIn("waiting", " ".join(approval.remember(self.folder, "laser", "machine", line, part_of="workshop")))
        self.assertIn("remember it first", approval.remember(self.folder, "x", "machine", line, part_of="nowhere")[0])
        approval.decide(self.folder, "all", True)
        self.assertIn("saved", approval.remember(self.folder, "laser", "machine", line, prop="watts", value="40")[0])
        laser = next(i for i in mapkit.build(self.folder)["items"] if i["id"] == "laser")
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

    def test_grading_catches_duplicates_and_direction(self):
        item = lambda i, rel=None: {"id": i, "title": i, "type": "machine", "rel": rel or {}, "fields": {}}
        case = next(c for c in self.run_.cases() if c["id"] == "link-needs")
        before = {"laser-cutter": item("laser-cutter")}
        good = {"laser-cutter": item("laser-cutter", {"needs": ["fume-extractor"]}), "fume-extractor": item("fume-extractor")}
        backwards = {"laser-cutter": item("laser-cutter"), "fume-extractor": item("fume-extractor", {"needs": ["laser-cutter"]})}
        self.assertEqual(self.run_.grade(case, before, good, "ok"), [])
        self.assertTrue(self.run_.grade(case, before, backwards, "ok"))


class AgentTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        import agent
        self.memory = agent.memory(self.root)
        self.note = mapkit.save_note(self.memory, "I prefer short replies. Dana runs billing.").name
        self.q = lambda words: f'stated | notes/{self.note}:L3 | "{words}"'

    def ids(self):
        return sorted(i["id"] for i in mapkit.build(self.memory)["items"])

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
        actions = [json.loads(l)["action"] for l in (self.memory / ".mapkit/log.jsonl").read_text().splitlines()]
        self.assertTrue({"saved", "queued", "approved", "rejected", "undone"} <= set(actions))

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
        mapkit.edit_map(folder, [{"set": "store", "type": "slot", "evidence": ["recalled | model | needed"]},
                                 {"set": "b-py", "needs": "store", "add_evidence": ['stated | material/code/b.py:L1 | "x = 1"']}])
        (code / "b.py").write_text("# moved\nx = 1\n")
        selfmap.refresh(folder, code)
        data = mapkit.build(folder)
        items = {i["id"]: i for i in data["items"]}
        self.assertEqual((data["problems"], items["a-py"]["fields"]["description"], items["b-py"]["rel"]["needs"]),
                         ([], "Does the thing.", ["store"]))
        (code / "a.py").unlink()
        selfmap.refresh(folder, code)
        self.assertEqual(sorted(i["id"] for i in mapkit.build(folder)["items"]), ["b-py", "store"])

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
        self.assertEqual(mapkit.build(self.root / "self")["problems"], [])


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
        self.assertEqual(len(mapkit.build(folder)["items"]), 1)
        self.call("/c/demo/review", {"do": "mode", "id": "review"})
        self.assertEqual(approval.mode(folder), "review")

    def test_start_a_blank_map(self):
        status, body = self.call("/new", {"pack": "general", "name": ""})
        self.assertEqual(status, 200)
        self.assertIn("What would you like to map?", body)
        self.assertTrue((self.root / "catalog/map.yaml").is_file())
        folder = next(p for p in self.root.iterdir() if p.name.startswith("map-"))
        self.assertEqual(self.call(f"/c/{folder.name}/map")[0], 200)
        self.assertIn("Web research", self.call(f"/c/{folder.name}")[1])
        self.assertEqual(json.loads(self.call(f"/c/{folder.name}/cms.json")[1])["items"], [])
        self.assertEqual(self.call(f"/c/{folder.name}/act", {"do": "mode", "to": "auto"})[0], 403)   # no X-Mapkit header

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

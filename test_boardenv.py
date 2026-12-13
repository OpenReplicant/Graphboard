"""A board as an environment (boardenv.py) and as a Cascode environment (cascode_board.py). Offline.

    CASCODE=/path/to/cascode ./test.sh's uv line with  -m unittest -q test_boardenv"""

import boards_in_memory as mem  # first: every board in memory
import json
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

import boardenv
import graphboard
import ledger

try:
    from cascode.core import ActionSpace, RecordedDecider
    from cascode.experiment.policies import plan_policy
    from cascode.loop.controller import EpisodeInfo, PairController
    CASCODE = True
except ImportError:
    CASCODE = False


class BoardEnvTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = graphboard.new_client(Path(self.tmp.name).resolve(), "Mem", pack="memory")

    def check_ledger(self, actor):
        """Every line the actor wrote is caused by one of its see lines, and the ledger replays to board.yaml."""
        sees = {row["seq"]: row for row in ledger.lines(self.folder, see=True)}
        mine = [row for row in ledger.lines(self.folder) if row["agent"] == actor]
        self.assertTrue(mine)
        for row in mine:
            self.assertIn(row["cause"], sees, row)
            self.assertEqual(sees[row["cause"]]["agent"], actor)
        self.assertEqual(ledger.replay(self.folder), mem.board(self.folder))
        self.assertEqual(ledger.verify(self.folder), (True, []))
        return sees, mine

    def test_observe_gives_text_candidates_and_a_see_line(self):
        env = boardenv.BoardEnv(self.folder, "agent")
        env.reset("Note what the person wants for lunch")
        d = boardenv.observe(self.folder, "agent")
        self.assertEqual(set(d), {"text", "fields", "candidates", "terminal"})
        self.assertIn("lunch", d["text"])
        self.assertIsInstance(d["candidates"], dict)
        self.assertEqual(d["fields"]["actions"]["ask"]["risk"], "read")
        self.assertEqual(d["fields"]["actions"]["note"]["risk"], "write")
        see = ledger.lines(self.folder, see=True)[-1]
        self.assertEqual((see["seq"], see["agent"]), (d["fields"]["see"], "agent"))
        json.dumps(d)

    def test_note_writes_an_item_caused_by_the_see_line(self):
        boardenv.BoardEnv(self.folder, "agent").reset("Note what the person likes")
        d = boardenv.observe(self.folder, "agent")
        r = boardenv.execute(self.folder, "agent", "note", {"words": "The person likes soup."})
        self.assertTrue(r["ok"], r)
        items = {i["id"]: i for i in graphboard.build(self.folder)["items"]}
        self.assertEqual(items[r["fields"]["item"]]["title"], "The person likes soup.")
        line = ledger.lines(self.folder)[-1]
        self.assertEqual((line["agent"], line["cause"]), ("agent", d["fields"]["see"]))
        json.dumps(r)
        self.check_ledger("agent")

    def test_ask_is_a_read_and_puts_a_question_to_the_person(self):
        self.assertEqual(boardenv.ACTIONS["ask"]["risk"], "read")
        boardenv.BoardEnv(self.folder, "agent").reset("Note what the person likes")
        r = boardenv.execute(self.folder, "agent", "ask", {"question": "Hot or cold soup?"})
        self.assertTrue(r["ok"], r)
        self.assertIn(["", "Hot or cold soup?"], graphboard.build(self.folder)["questions"])
        self.check_ledger("agent")       # no see before it: execute observed first

    def test_finish_ends_and_unknown_or_empty_actions_are_refused(self):
        self.assertTrue(boardenv.execute(self.folder, "agent", "finish", {})["terminal"])
        self.assertFalse(boardenv.execute(self.folder, "agent", "delete", {})["ok"])
        self.assertFalse(boardenv.execute(self.folder, "agent", "note", {"words": " "})["ok"])
        self.assertEqual(ledger.lines(self.folder), [])

    def test_the_stand_in_window_serves_when_window_py_is_absent(self):
        with unittest.mock.patch.dict(sys.modules, {"window": None}):
            boardenv.BoardEnv(self.folder, "agent").reset("Note the deadline")
            d = boardenv.observe(self.folder, "agent")
            self.assertIn("Goal: Note the deadline", d["text"])
            r = boardenv.execute(self.folder, "agent", "note", {"words": "It is Friday."})
            self.assertTrue(r["ok"], r)
            self.assertEqual(ledger.lines(self.folder)[-1]["cause"], d["fields"]["see"])

    @unittest.skipUnless(CASCODE, "Cascode is not importable (set CASCODE to its checkout)")
    def test_a_whole_episode_driven_by_cascode(self):
        import cascode_board
        env = cascode_board.ScriptedBoard(2)
        self.addCleanup(env.close)
        self.folder = env.folder
        space = ActionSpace.from_dict({"actions": cascode_board.actions(), "confirm": {"via": "none"}})
        plan = cascode_board.oracle_plan(2)
        res = PairController(space, cascode_board.PublicView(env), RecordedDecider(plan_policy(plan))).run(
            env.goal, EpisodeInfo("r", cascode_board.ENV_ID, seed=2))
        self.assertTrue(env.goal_met(), res.trace)
        executed = [s for s in res.run.steps if s.verdict == "run"]
        self.assertEqual([s.action for s in executed], ["note"])
        self.assertEqual(res.run.steps[-1].verdict, "finish")
        sees, mine = self.check_ledger("agent")
        self.assertGreaterEqual(len(sees), len(executed))
        self.assertEqual(len(mine), len([s for s in executed if s.action in ("note", "ask")]))

    @unittest.skipUnless(CASCODE, "Cascode is not importable (set CASCODE to its checkout)")
    def test_the_kit_registers_and_its_sealed_map_matches_the_actions(self):
        import cascode_board
        from cascode.experiment import envkit
        with unittest.mock.patch.object(envkit, "_registered", {}):
            kit = cascode_board.register_kit()
            self.assertIs(cascode_board.register_kit().make, kit.make)
            self.assertEqual(envkit.available()[cascode_board.ENV_ID], "registered")
        sealed = json.loads(kit.sealed_path.read_text())
        self.assertEqual(sealed["env_id"], kit.env_id)
        self.assertEqual({k: v["risk"] for k, v in sealed["actions"].items()},
                         {k: v["risk"] for k, v in kit.actions().items()})
        self.assertEqual({k: v["risk"] for k, v in sealed["actions"].items()},
                         {k: v["risk"] for k, v in boardenv.ACTIONS.items()})
        raw, goal = kit.raw_samples(None, [0])[0]
        self.assertEqual(goal, kit.goal_for_seed(0))
        self.assertIn("soup", " ".join(raw["candidates"]["words"]))


if __name__ == "__main__":
    unittest.main()

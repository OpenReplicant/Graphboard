"""A graphboard board as a Cascode environment (env_id "graphboard"): Cascode's host bindings, an EnvKit.

Each seed is a small scripted episode on a fresh memory board in a temporary folder: the goal is put on the board, and
the agent should note one fact the goal names, then finish. The scripted board offers the words to note as candidates
(`words`), so a System 1, which only chooses, can take the step; on a real board the window offers no words and `note`
is System 2's to write (`author: s2`, boardenv.ACTIONS).

    import cascode_board; cascode_board.register_kit()      # then Cascode's envkit.get("graphboard")

Cascode is imported only inside the functions here: importing this module needs graphboard alone."""

import tempfile
from pathlib import Path

import graphboard
from boardenv import BoardEnv

ENV_ID = "graphboard"
ACTOR = "agent"
SEALED = Path(__file__).resolve().parent / "skills" / "board-env" / "sealed.actions.json"
SCRIPT = [("Find out what the person wants for lunch, and note it", "The person wants soup for lunch."),
          ("Note which day the team meets", "The team meets on Tuesday."),
          ("Note who owns the budget", "Dana owns the budget."),
          ("Note where the spare keys are", "The spare keys are in the blue drawer."),
          ("Note the deadline for the report", "The report is due on Friday.")]
DECOYS = ("The person dislikes meetings.", "Nothing is known yet.")


def actions():
    """The declarations for the scripted board: `words` chosen from the offered candidates."""
    return {"note": {"description": "Keep these words on the board as a note", "risk": "write",
                     "params": {"words": {"from": "words", "instructions": "The words the goal asks to note"}}},
            "ask": {"description": "Ask the person a question", "risk": "read",
                    "params": {"question": {"from": "questions"}}}}


def script(seed):
    return SCRIPT[int(seed) % len(SCRIPT)]


class ScriptedBoard(BoardEnv):
    """The evaluator's handle: a fresh memory board, its seed and goal, and goal_met() (never on the decision path)."""

    def __init__(self, seed):
        self.seed = int(seed)
        self._tmp = tempfile.TemporaryDirectory(prefix="graphboard-env-")
        folder = graphboard.new_client(Path(self._tmp.name), f"Episode {self.seed}", pack="memory")
        super().__init__(folder, ACTOR, offer={"words": [script(self.seed)[1], *DECOYS],
                                               "questions": ["What should I note?"]})
        self.goal, self.answer = script(self.seed)

    def goal_met(self):
        from board import Board
        return any(i.get("title") == self.answer and i.get("type") in ("note", "observation", "fact")
                   for i in Board(self.folder).items()["items"])

    def close(self):
        self._tmp.cleanup()


class PublicView:
    """What the decision path holds: observe and execute, nothing of the goal check."""

    def __init__(self, env):
        self._env = env

    def reset(self, goal=None):
        return self._env.reset(goal)

    def observe(self):
        return self._env.observe()

    def execute(self, action, params):
        return self._env.execute(action, params)

    def raw(self):
        return self._env.raw()

    def close(self):
        return self._env.close()


def oracle_plan(seed, space=None):
    return [("note", {"words": script(seed)[1]})]


def _first_raw(seed):
    env = ScriptedBoard(seed)
    try:
        env.reset(env.goal)
        return env.raw(), env.goal
    finally:
        env.close()


def kit():
    from cascode.experiment.envkit import EnvKit

    def initial_fields_with(observer):
        return lambda case: observer(_first_raw(case["seed"])[0], case["goal"], None)["fields"]

    return EnvKit(env_id=ENV_ID, sealed_path=SEALED, make=ScriptedBoard, view=PublicView,
                  raw_samples=lambda space, seeds: [_first_raw(s) for s in seeds],
                  goal_for_seed=lambda s: script(s)[0], initial_fields_with=initial_fields_with,
                  kind_of=lambda s: "note", oracle_plan=oracle_plan, sample_seeds=range(0, len(SCRIPT)),
                  max_steps=6, actions=actions)


def register_kit():
    """Register the kit in this process (once; a second call is a no-op)."""
    from cascode.experiment import envkit
    if ENV_ID not in envkit.available():
        envkit.register(ENV_ID, kit)
    return envkit.get(ENV_ID)


__all__ = ["ENV_ID", "ScriptedBoard", "PublicView", "kit", "register_kit", "oracle_plan"]

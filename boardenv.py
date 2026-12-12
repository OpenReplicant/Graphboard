"""A board as an environment an agent acts in: observe what its window holds, then execute one action.

The shape is Cascode's (cascode/core/env.py: reset, observe, execute, close; an observation is text, fields, candidates
and terminal), but Cascode is never imported at the top: graphboard runs without it. When Cascode is importable,
`BoardEnv` returns its Observation and Result; otherwise plain objects with the same fields.

    observe     the agent's window (window.window), which records a see line in the board's ledger
    note        keep the agent's words on the board as an item (a write), caused by the latest see line
    ask         put a question to the person (a read: it changes nothing the agent relies on)
    finish      end the episode

`observe(folder, actor, message)` and `execute(folder, actor, action, params)` are the same as plain functions returning
JSON-able dicts, for the MCP tools and the HTTP routes. The actor always comes from the connection, never from params."""

from pathlib import Path

import graphboard
import ledger as ledgers
from board import Board

ACTIONS = {"note": {"description": "Keep these words on the board as a note", "risk": "write",
                    "params": {"words": {"author": "s2"}}},
           "ask": {"description": "Ask the person a question", "risk": "read",
                   "params": {"question": {"author": "s2"}}}}
NOTE_TYPES = ("note", "observation", "fact")      # the first the board defines holds a note


def _window(folder, actor, message):
    """The real window when window.py is there; else a minimal one: the goals on the board, and a see line."""
    try:
        import window
        see = getattr(window, "window", None)
    except ImportError:
        see = None
    if see is not None:
        return see(folder, agent=actor, message=message, record=True)
    return _stand_in(folder, actor, message)


def _stand_in(folder, actor, message):
    items = Board(folder, actor).items()["items"]
    goals = [i.get("title") or i["id"] for i in items if i.get("type") == "goal"]
    notes = [i.get("title") or i["id"] for i in items if i.get("type") in NOTE_TYPES]
    text = "\n".join([*(f"Goal: {g}" for g in goals), *(f"Noted: {n}" for n in notes),
                      *([f"Message: {message}"] if message else [])]) or "The board is empty."
    last = ledgers.last(folder)
    based_on = last["seq"] if last else None
    line = ledgers.append(folder, "see", actor, "window", window=text, based_on=based_on)
    return {"text": text, "claims": [], "budget": None, "fields": {"goals": goals}, "candidates": {},
            "actions": {name: {"description": a["description"], "params": {p: dict(d) for p, d in a["params"].items()},
                               "risk": a["risk"]}
                        for name, a in ACTIONS.items()},
            "see": line["seq"], "based_on": based_on}


def observe(folder, actor, message="", offer=None):
    """The window as Cascode's observation, JSON-able: {text, fields, candidates, terminal}. OFFER: more candidates."""
    w = _window(Path(folder).resolve(), actor, message)
    fields = {**(w.get("fields") or {}), "see": w.get("see"), "based_on": w.get("based_on"),
              "actions": w.get("actions") or {}}
    return {"text": w.get("text", ""), "fields": fields,
            "candidates": {**(w.get("candidates") or {}), **(offer or {})}, "terminal": False}


def _cite(folder, words, actor):
    words = " ".join(str(words).split()).replace('"', "'")
    path = graphboard.save_note(folder, words, source=actor)
    return words, f'stated | notes/{path.name}:L3 | "{words[:200]}"'


def _types(folder):
    return set((graphboard.build(folder).get("style") or {}).get("types") or {})


def _free_id(items, stem):
    taken = {i["id"] for i in items}
    stem = stem or "note"
    n, out = 1, stem
    while out in taken:
        n += 1
        out = f"{stem}-{n}"
    return out


def _last_see(folder, actor):
    return next((row["seq"] for row in reversed(ledgers.lines(folder, see=True)) if row.get("agent") == actor), None)


def _saved(lines):
    return not any(str(x).startswith("nothing written") for x in lines)


def execute(folder, actor, action, params=None, see=None, based_on=None):
    """One action as Cascode's result, JSON-able: {ok, text, fields, terminal}. SEE: the see line it acted on (else the
    actor's latest, else a fresh observation first), which every ledger line it writes names as its cause."""
    folder, params = Path(folder).resolve(), dict(params or {})
    if action == "finish":
        return {"ok": True, "text": "finished", "fields": {}, "terminal": True}
    if action not in ACTIONS:
        return {"ok": False, "text": f"no action {action!r}; there is {', '.join([*ACTIONS, 'finish'])}",
                "fields": {}, "terminal": False}
    key = next(iter(ACTIONS[action]["params"]))
    words = str(params.get(key) or "").strip()
    if not words:
        return {"ok": False, "text": f"{action} needs {key}", "fields": {}, "terminal": False}
    if see is None:
        see = _last_see(folder, actor) or observe(folder, actor)["fields"]["see"]
    here = Board(folder, actor)
    items = here.items()["items"]
    words, evidence = _cite(folder, words, actor)
    how = {"cause": see, **({"based_on": based_on} if based_on is not None else {})}
    if action == "note":
        types = _types(folder)
        kind = next((t for t in NOTE_TYPES if t in types), None)
        changes = [] if kind else [{"define_type": "note", "note": "what an agent noted on the board"}]
        item = _free_id(items, "note-" + graphboard.slugify(words)[:40].strip("-"))
        changes.append({"set": item, "type": kind or "note", "title": words, "evidence": [evidence]})
        lines = here.observe(changes, **how)
    else:
        item = None
        lines = []
        if "message" in _types(folder):            # a message item addressed to the person, where the board has one
            item = _free_id(items, "message-" + graphboard.slugify(words)[:40].strip("-"))
            msg = {"set": item, "type": "message", "title": words, "addressedTo": ledgers.person(folder),
                   "evidence": [evidence]}
            if _saved(here.observe([msg], dry_run=True, **how)):
                lines = here.observe([msg], **how)
            else:
                item = None
        if item is None:                           # else the board's own open question
            lines = here.observe([{"ask": words}], **how)
    ok = _saved(lines)
    last = ledgers.last(folder)
    return {"ok": ok, "text": "\n".join(map(str, lines)),
            "fields": {"item": item, "see": see, "seq": last["seq"] if last else None}, "terminal": False}


def _cascode():
    try:
        from cascode.core import Observation, Result
        return Observation, Result
    except ImportError:
        return None, None


class _Plain:
    def __init__(self, **kw):
        self.__dict__.update(kw)

    def to_dict(self):
        return dict(self.__dict__)


class BoardEnv:
    """Cascode's Environment over one board, acting as ACTOR (from the connection). OFFER: candidates added to every
    observation (a scripted episode offers the words System 1 may choose; the real window offers its own)."""

    def __init__(self, folder, actor, offer=None):
        self.folder, self.actor, self.offer = Path(folder).resolve(), str(actor), dict(offer or {})
        self.message, self.see, self.based_on, self.done, self.goal = "", None, None, False, None

    def reset(self, goal=None):
        self.done, self.see, self.goal = False, None, goal
        if goal:
            items = Board(self.folder, self.actor).items()["items"]
            if not any(i.get("type") == "goal" and i.get("title") == " ".join(str(goal).split()) for i in items):
                words, evidence = _cite(self.folder, goal, self.actor)
                item = _free_id(items, "goal-" + graphboard.slugify(words)[:40].strip("-"))
                # the goal is the operator's, not the agent's: recorded as the person's
                Board(self.folder).observe([{"set": item, "type": "goal", "title": words, "evidence": [evidence]}],
                                           activity="goal")

    def raw(self):
        return observe(self.folder, self.actor, self.message, self.offer)

    def observe(self):
        d = self.raw()
        self.see, self.based_on = d["fields"]["see"], d["fields"]["based_on"]
        d["terminal"] = self.done
        Observation, _ = _cascode()
        return (Observation or _Plain)(**d)

    def execute(self, action, params):
        d = execute(self.folder, self.actor, action, params, see=self.see, based_on=self.based_on)
        self.done = self.done or d["terminal"]
        _, Result = _cascode()
        return (Result or _Plain)(**d)

    def close(self):
        pass

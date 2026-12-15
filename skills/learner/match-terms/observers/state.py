"""Match-terms observer: two terms of the catalog -> Observation (contracts section 1).

raw: {"a": {"term", "label"?, "definition"?, "notes"?, "examples"?, "parents"?}, "b": {...}}.

Pure function: standard library only, no I/O, no clock, no randomness.
"""

LIMIT = 400
USE = 300         # characters of a term's notes, and of its examples


def show(t):
    text = f"{t.get('term')} ({t.get('label') or ''})"
    if t.get("definition"):
        text += ": " + str(t["definition"])[:LIMIT]
    if t.get("notes"):
        text += " Use: " + " ".join(map(str, t["notes"]))[:USE]
    if t.get("examples"):
        text += " Examples: " + " ".join(map(str, t["examples"]))[:USE]
    if t.get("parents"):
        text += " A kind of " + ", ".join(map(str, t["parents"][:3])) + "."
    return text


def observe(raw, goal, prev):
    a, b = (raw.get(k) if isinstance(raw.get(k), dict) else {} for k in ("a", "b"))
    return {
        "text": f"A: {show(a)}\nB: {show(b)}",
        "fields": {"a": str(a.get("term") or ""), "b": str(b.get("term") or "")},
        "candidates": {},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }

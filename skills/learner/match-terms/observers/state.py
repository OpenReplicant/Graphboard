"""Match-terms observer: two terms of the catalog -> Observation (contracts section 1).

raw: {"a": {"term", "label"?, "definition"?, "parents"?}, "b": {...}, "context"?: how A and B came to be asked about}.

Pure function: standard library only, no I/O, no clock, no randomness.
"""

LIMIT = 400


def show(t):
    text = f"{t.get('term')} ({t.get('label') or ''})"
    if t.get("definition"):
        text += ": " + str(t["definition"])[:LIMIT]
    if t.get("parents"):
        text += " A kind of " + ", ".join(map(str, t["parents"][:3])) + "."
    return text


def observe(raw, goal, prev):
    a, b = (raw.get(k) if isinstance(raw.get(k), dict) else {} for k in ("a", "b"))
    return {
        "text": (str(raw["context"])[:LIMIT] + "\n" if raw.get("context") else "") + f"A: {show(a)}\nB: {show(b)}",
        "fields": {"a": str(a.get("term") or ""), "b": str(b.get("term") or "")},
        "candidates": {},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }

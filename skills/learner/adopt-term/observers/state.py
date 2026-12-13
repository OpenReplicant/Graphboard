"""Adopt-term observer: one word of a board and the catalog terms found for it -> Observation (contracts section 1).

raw: {"word", "kind": "type" | "relation", "note"?, "labels"?: [from, to], "examples"?: [text], "pack"?,
      "terms": [{"term", "label"?, "definition"?, "parents"?: [..], "domain"?, "range"?}]}
graphboard's learner sends the terms its catalog search found, nearest first.

Pure function: standard library only, no I/O, no clock, no randomness.
"""

LIMIT = 300       # characters of each definition shown


def ends(v):
    """A property's domain or range as words: 'anything' when it has none."""
    v = v if isinstance(v, list) else [v] if v else []
    return " or ".join(map(str, v)) or "anything"


def line(t):
    text = str(t.get("label") or "")
    if t.get("definition"):
        text += ": " + str(t["definition"])[:LIMIT]
    if t.get("parents"):
        text += " (a kind of " + ", ".join(map(str, t["parents"][:3])) + ")"
    if t.get("domain") or t.get("range"):
        text += f" (from {ends(t.get('domain'))} to {ends(t.get('range'))})"
    return text


def observe(raw, goal, prev):
    word, kind = str(raw.get("word") or ""), str(raw.get("kind") or "type")
    terms = [t for t in raw.get("terms") or [] if isinstance(t, dict) and t.get("term")]
    out = [f"A board uses the word {word!r} as a {kind}."]
    if raw.get("note"):
        out.append(f"It means: {raw['note']}")
    if raw.get("labels"):
        out.append("Read from each end: " + " / ".join(map(str, raw["labels"])))
    if raw.get("pack"):
        out.append(f"The board maps: {raw['pack']}")
    if raw.get("examples"):
        out.append("On the board: " + "; ".join(map(str, raw["examples"][:5])))
    out.append("Terms found in the catalog, nearest first:")
    out += [f"- {t['term']}: {line(t)}" for t in terms]
    return {
        "text": "\n".join(out),
        "fields": {"word": word, "kind": kind},
        "candidates": {"terms": {str(t["term"]): line(t) for t in terms}},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }

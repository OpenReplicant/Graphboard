"""Keeping evaluation material out of a graph that ships or answers decisions: a backstop, by name only.

    sealed: true                 # in client.yaml; also: [more, names]

A sealed graph may hold no field, relation or type named like a grader's output, and neither may the state of a request
to it. Names are matched whole (case and punctuation aside), so return_policy is not return. A value under an innocent
name is not caught: whoever writes the graph keeps gold out of reach."""

import re
from pathlib import Path

import yaml

NAMES = ("reward", "rewards", "return", "goal_met", "success", "label", "labels", "gold", "gold_label", "gold_answer",
         "expected", "expected_answer", "grade", "grader", "grader_verdict", "verdict", "held", "held_out", "held_correct")


def plain(name):
    return re.sub(r"[^a-z0-9]", "", str(name).lower())


def denied(folder):
    """The names a graph in FOLDER may not use, or an empty set if it is not sealed."""
    try:
        sealed = (yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}).get("sealed")
    except (OSError, yaml.YAMLError, AttributeError):
        return set()
    if not sealed:
        return set()
    more = sealed if isinstance(sealed, list) else []
    return {plain(n) for n in [*NAMES, *more]}


def found(value, names):
    """The denied keys anywhere in VALUE."""
    if isinstance(value, dict):
        return [str(k) for k in value if plain(k) in names] + [x for v in value.values() for x in found(v, names)]
    return [x for v in value for x in found(v, names)] if isinstance(value, list) else []


def in_items(folder, items):
    """Problems with a built board's ITEMS."""
    names = denied(folder)
    out = []
    for i in items if names else []:
        used = [k for k in [i["type"], *i["fields"], *i["rel"]] if plain(k) in names]
        used += found(i.get("link_fields") or {}, names)
        out += [f"{i['id']}: sealed, and {n} names evaluation material" for n in dict.fromkeys(used)]
    return out


def refuse_request(folder, state):
    names = denied(folder)
    if not names:
        return
    facts = state.get("facts") if isinstance(state.get("facts"), dict) else {}
    used = found(state, names)
    for part, key in (("nodes", "type"), ("edges", "relation")):
        used += [str(r[key]) for r in facts.get(part) or [] if isinstance(r, dict) and plain(r.get(key)) in names]
    if used:
        raise ValueError(f"sealed: the request names evaluation material: {', '.join(dict.fromkeys(used))}")

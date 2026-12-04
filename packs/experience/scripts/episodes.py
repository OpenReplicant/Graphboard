"""Episodes and what can be learned from them without a model.

A step is one line of material/episodes/<episode>.jsonl:
    {"episode": id, "step": n, "action": name, "before": {feature: value}, "after": {feature: value}}
A step may also carry "params": {name: value}. A feature is a flat name. Things in a list are named in brackets:
objects[green key].forward, whose general form is objects.forward. An effect is what happened to a feature across a
step: same; a number added; the (negated) value a neighbouring feature had; the action's parameter, or a list gaining
or losing it; becomes a value; or gone. Several may describe one change; a rule takes the one that describes most.
A rule is a small tree: for an action and a general feature, up to two conditions, then an effect.

A world's client.yaml may name features to leave out:  experience: {ignore: [feature, ...]}

Every fifth episode (by name) is held back from learning and used only to score."""

import json
import re
from collections import Counter, defaultdict
from pathlib import Path

INSTANCE = re.compile(r"\[[^\]]*\]")
HOLD = 5
DEPTH = 2
LEAST = 3          # examples a branch needs
GAIN = 3           # more right answers a condition must buy


def settings(folder):
    import yaml
    try:
        return (yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}).get("experience") or {}
    except OSError:
        return {}


def listed_things(observation, prefix=""):
    """The names that hold lists of things. An empty list alone cannot say which kind it is."""
    found = set()
    for key, value in observation.items():
        if isinstance(value, dict):
            found |= listed_things(value, prefix + str(key) + ".")
        elif isinstance(value, list) and any(isinstance(v, dict) for v in value):
            found.add(prefix + str(key))
    return found


def flatten(observation, how=None, prefix="", out=None):
    """Nested observation to flat features. Long text is dropped: it restates the rest."""
    how, out = how or {}, {} if out is None else out
    for key, value in observation.items():
        name = prefix + str(key)
        if name in how.get("ignore", []):
            continue
        if isinstance(value, dict):
            flatten(value, how, name + ".", out)
        elif isinstance(value, list) and name in how.get("things", ()):
            for thing in (v for v in value if isinstance(v, dict)):
                label = " ".join(str(v) for v in thing.values() if isinstance(v, str)) or str(len(out))
                numbers = {k: v for k, v in thing.items() if not isinstance(v, str)}
                for k, v in (numbers or {"present": True}).items():
                    out[f"{name}[{label}].{k}"] = v
        elif isinstance(value, list):
            out[name] = sorted(map(str, value))
            out[name + ".count"] = len(value)
        elif not (isinstance(value, str) and len(value) > 60):
            out[name] = value
    return out


def load(folder):
    """{episode: [step, ...]}, each step with where it was read from."""
    found = {}
    for path in sorted((Path(folder) / "material" / "episodes").glob("*.jsonl")):
        for n, line in enumerate(path.read_text().splitlines(), 1):
            if line.strip():
                step = json.loads(line)
                step["at"] = (path.relative_to(folder).as_posix(), n, line)
                found.setdefault(str(step["episode"]), []).append(step)
    return found


def split(episodes):
    names = sorted(episodes)
    held = set(names[HOLD - 1::HOLD])
    return ([s for n in names if n not in held for s in episodes[n]],
            [s for n in names if n in held for s in episodes[n]])


def evidence(at, trust="inferred"):
    """An evidence line pointing at a step: the part of its line that names the episode, step and action. An action's
    being there is stated by the log; a rule drawn from many steps is inferred."""
    path, n, line = at
    cut = line.find(', "params"')
    return f'{trust} | {path}:L{n} | "{line[:cut] if cut > 0 else line[:80]}"'


def number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def neighbours(before, key):
    """{short name: value} of the numbers beside KEY: the same listed thing's, or the same group's."""
    cut = key.rfind(".")
    if cut < 0:
        return {}
    group = key[:cut + 1]
    return {k[len(group):]: v for k, v in before.items() if k.startswith(group) and "." not in k[len(group):] and number(v)}


def effects(step, key):
    """Every effect that describes what happened to KEY, the more telling first."""
    before, after, params = step["before"], step["after"], step.get("params") or {}
    if key not in after:
        return ["gone"]
    a, b = before.get(key), after[key]
    found = ["same"] if key in before and a == b else []
    if isinstance(a, list) and isinstance(b, list):
        for name, value in sorted(params.items()):
            if sorted(a + [str(value)]) == b:
                found.append(f"gains its {name}")
            if str(value) in a:
                rest = list(a)
                rest.remove(str(value))
                if rest == b:
                    found.append(f"loses its {name}")
    else:
        found += [f"becomes its {name}" for name, value in sorted(params.items()) if b == value]
    if number(a) and number(b) and a != b:
        found.append(f"{b - a:+g}")
    if number(b):
        for name, value in sorted(neighbours(before, key).items()):
            if name != key.rsplit(".", 1)[-1]:
                found += [f"takes {name}"] if b == value else []
                found += [f"takes minus {name}"] if b == -value else []
    if "same" not in found:
        found.append("becomes " + json.dumps(b))
    return found


def examples(steps):
    """(action, general feature) -> [(context, effects, step)], for every feature present before a step."""
    out = defaultdict(list)
    for step in steps:
        before = step["before"]
        shared = {k: v for k, v in before.items() if "[" not in k}
        shared.update({f"the {k} given": v for k, v in (step.get("params") or {}).items()})
        for key, value in before.items():
            context = dict(shared, **{"its value": value})
            if "[" in key:
                thing = key[:key.index("]") + 1]
                context.update({"its " + k[len(thing) + 1:]: v for k, v in before.items() if k.startswith(thing + ".")})
            out[step["action"], INSTANCE.sub("", key)].append((context, effects(step, key), step))
    return out


def common(rows):
    """(the effect that describes most rows, how many). Ties go to "same", then the more telling."""
    count, rank = Counter(), {}
    for _, found, _ in rows:
        for i, e in enumerate(found):
            count[e] += 1
            rank[e] = min(rank.get(e, 99), -1 if e == "same" else i)
    return min(count.items(), key=lambda kv: (-kv[1], rank[kv[0]], kv[0]))


def grow(rows, depth=0):
    """A tree: {"effect"} or {"if": (feature, value), "then": tree, "else": tree}."""
    best_effect, right = common(rows)
    leaf = {"effect": best_effect}
    if depth >= DEPTH or right == len(rows):
        return leaf
    tests = defaultdict(list)
    for i, (context, _, _) in enumerate(rows):
        for k, v in context.items():
            tests[k, json.dumps(v)].append(i)
    best, gain = None, GAIN - 1
    for test, hit in sorted(tests.items()):
        if not LEAST <= len(hit) <= len(rows) - LEAST:
            continue
        chosen = set(hit)
        yes = [rows[i] for i in hit]
        no = [r for i, r in enumerate(rows) if i not in chosen]
        better = common(yes)[1] + common(no)[1] - right
        if better > gain:
            best, gain = (test, yes, no), better
    if not best:
        return leaf
    test, yes, no = best
    return {"if": test, "then": grow(yes, depth + 1), "else": grow(no, depth + 1)}


def holds(test, context):
    key, value = test
    return key in context and json.dumps(context[key]) == value


def walk(tree, context, path=()):
    """(the effect predicted, the conditions that led there)."""
    if "effect" in tree:
        return tree["effect"], path
    yes = holds(tree["if"], context)
    return walk(tree["then" if yes else "else"], context, path + ((tree["if"], yes),))


def learn(steps):
    return {key: grow(rows) for key, rows in examples(steps).items()}


def judged(trees, steps):
    """[(action, feature, conditions, predicted, actual effects, step)] for every feature of every step, including
    ones that appeared (which no rule here can foresee)."""
    out = []
    for (action, feature), rows in examples(steps).items():
        for context, actual, step in rows:
            predicted, path = walk(trees[action, feature], context) if (action, feature) in trees else ("same", ())
            out.append((action, feature, path, predicted, actual, step))
    for step in steps:
        for key in step["after"].keys() - step["before"].keys():
            out.append((step["action"], INSTANCE.sub("", key), (), "same", ["appears"], step))
    return out


def measure(rows):
    """All features, the ones that changed, false alarms, and steps predicted whole."""
    changed = [r for r in rows if "same" not in r[4]]
    quiet = [r for r in rows if "same" in r[4]]
    steps = defaultdict(lambda: True)
    for r in rows:
        steps[r[5]["at"][:2]] &= r[3] in r[4]
    return {"features": (sum(r[3] in r[4] for r in rows), len(rows)),
            "changes foreseen": (sum(r[3] in r[4] for r in changed), len(changed)),
            "false alarms": (sum(r[3] != "same" for r in quiet), len(quiet)),
            "whole steps": (sum(steps.values()), len(steps))}

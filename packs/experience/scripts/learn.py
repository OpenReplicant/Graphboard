#!/usr/bin/env python3
"""Rules for what each action changes, learned from the episodes not held back. Prints changes: one rule item for
each branch that predicts a change, with how often it was right where it was learned and on the held-back episodes.
Rules this made before and no longer finds are dropped; anything else in the board is left alone."""
import hashlib
import json
import sys
from collections import defaultdict
from pathlib import Path

import episodes
from traces import existing


def words(path):
    return " and ".join(f"{k} {'is' if yes else 'is not'} {json.loads(v)!r}".replace("'", "") for (k, v), yes in path)


def rules(folder):
    learned, held = episodes.split(episodes.load(folder))
    if not learned:
        raise SystemExit("not enough episodes: run the traces encoder first")
    trees = episodes.learn(learned)
    tally = {}
    for part, steps in (("seen", learned), ("held", held)):
        for action, feature, path, predicted, actual, step in episodes.judged(trees, steps):
            if predicted == "same":
                continue
            row = tally.setdefault((action, feature, path, predicted), {"seen": [0, 0], "held": [0, 0], "example": None})
            row[part][0] += predicted in actual
            row[part][1] += 1
            if predicted in actual and row["example"] is None:
                row["example"] = step
    return {key: row for key, row in tally.items() if row["seen"][0] >= episodes.LEAST and row["example"]}


def slug(feature):
    return "fact-" + "".join(c if c.isalnum() else "-" for c in feature)[:48] + "-" + hashlib.sha1(feature.encode()).hexdigest()[:4]


def signature(path):
    return " & ".join(f"{k}{'=' if yes else '!='}{json.loads(v)}" for (k, v), yes in path) or "always"


def transitions(folder, current):
    """For each feature some action changes, counts of what each action did to it, over the episodes learned from:
    fields of a transition link, from the feature to the one its new value comes from (itself, mostly). The counts are
    a Dirichlet posterior's over a flat prior of 1, split by the conditions the action's rule tests: counts[action]
    [signature][effect], the signature "feature=value & feature!=value", or "always". At most two conditions.
    changes has the same keys with typed outcomes, "old -> new" as JSON values ("absent" when gone), the fact being the
    link's source; counts keeps the readable labels.
    Where an action has made a feature appear, the signature "absent" counts the steps it was not there before:
    "absent -> value", or "absent -> absent"."""
    learned, _ = episodes.split(episodes.load(folder))
    rows = episodes.examples(learned)
    trees = episodes.learn(learned)
    links, seen, taken, moves = defaultdict(dict), {}, defaultdict(int), defaultdict(dict)
    for (action, feature), found in sorted(rows.items()):
        usual = [e for e in (episodes.common(found)[0],) if e != "same"]
        changed = [step for _, effects, step in found if "same" not in effects]
        if not changed:
            continue
        counts, total, changes = {}, defaultdict(int), {}
        for context, effects, step in found:
            predicted, path = episodes.walk(trees[action, feature], context)
            effect = ("same" if "same" in effects else predicted if predicted in effects
                      else usual[0] if usual and usual[0] in effects else effects[0])
            under = counts.setdefault(signature(path), {})
            under[effect] = under.get(effect, 0) + 1
            total[effect] += 1
            typed = changes.setdefault(signature(path), {})
            at = (step["at"][:2], feature)
            names = [n for n in step["before"] if episodes.INSTANCE.sub("", n) == feature]
            name = names[taken[at]]            # examples() gives a step's instances in this order
            taken[at] += 1
            new = json.dumps(step["after"][name]) if name in step["after"] else "absent"
            move = f"{json.dumps(step['before'][name])} -> {new}"
            typed[move] = typed.get(move, 0) + 1
        best = max((e for e in total if e != "same"), key=lambda e: (total[e], e))
        target = feature
        if best.startswith("takes "):
            other = feature.rsplit(".", 1)[0] + "." + best.removeprefix("takes ").removeprefix("minus ")
            target = other if "." in feature and any(k[1] == other for k in rows) else feature
        links[feature].setdefault(target, {})[action] = counts
        moves[feature, target][action] = changes
        seen.setdefault(feature, changed[0])
        seen.setdefault(target, changed[0])
    general = lambda observation: {episodes.INSTANCE.sub("", k) for k in observation}
    appeared = {(step["action"], episodes.INSTANCE.sub("", k)) for step in learned for k in step["after"].keys() - step["before"].keys()
                if episodes.INSTANCE.sub("", k) not in general(step["before"])}
    for action, feature in sorted(appeared):
        counts, changes = {}, {}
        for step in learned:
            if step["action"] != action or feature in general(step["before"]):
                continue
            new = [v for k, v in step["after"].items() if episodes.INSTANCE.sub("", k) == feature]
            for move in [f"absent -> {json.dumps(v)}" for v in new] or ["absent -> absent"]:
                changes[move] = changes.get(move, 0) + 1
                label = "appears" if new else "same"
                counts[label] = counts.get(label, 0) + 1
            if new:
                seen.setdefault(feature, step)
        links[feature].setdefault(feature, {}).setdefault(action, {})["absent"] = counts
        moves[feature, feature].setdefault(action, {})["absent"] = changes
    out = []
    for feature, step in sorted(seen.items()):
        targets = links.get(feature, {})
        fields = {"title": feature, "from": "experience",
                  "transition": sorted(map(slug, targets)) or None,
                  "link_fields": {f"transition:{slug(t)}": {"prior": 1, "counts": c, "changes": moves[feature, t]} for t, c in sorted(targets.items())} or None}
        old = current.get(slug(feature))
        if old is None or any(old.get(k) != v for k, v in fields.items()):
            if old and old.get("link_fields"):
                out.append({"set": slug(feature), "link_fields": None})
            out.append({"set": slug(feature), "type": "fact", **{k: v for k, v in fields.items() if v is not None or old},
                        "evidence": [episodes.evidence(step["at"])]})
    return out, {slug(f) for f in seen}


def main(folder):
    folder = Path(folder)
    changes, made = [], set()
    current = existing(folder)
    for (action, feature, path, predicted), row in sorted(rules(folder).items(), key=lambda kv: str(kv[0])):
        mark = hashlib.sha1(repr((action, feature, path, predicted)).encode()).hexdigest()[:6]
        name = f"rule-{action}-{feature}-{mark}".replace("_", "-").replace(".", "-")
        made.add(name)
        title = f"{action}: {feature} {predicted}" + (f" when {words(path)}" if path else "")
        fields = {"title": title, "seen": row["seen"][1], "seen_correct": row["seen"][0],
                  "held": row["held"][1], "held_correct": row["held"][0], "from": "experience"}
        old = current.get(name)
        if old is None or any(old.get(k) != v for k, v in fields.items()):
            changes.append({"set": name, "type": "rule", **fields, "about": f"act-{action}".replace("_", "-"),
                            "evidence": [episodes.evidence(row["example"]["at"])]})
    facts, kept = transitions(folder, current)
    changes += facts
    made |= kept
    changes += [{"drop": n} for n, f in current.items() if f.get("from") == "experience" and n not in made]
    print(json.dumps(changes))


if __name__ == "__main__":
    main(sys.argv[1])

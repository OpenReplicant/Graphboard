#!/usr/bin/env python3
"""Rules for what each action changes, learned from the episodes not held back. Prints changes: one rule item for
each branch that predicts a change, with how often it was right where it was learned and on the held-back episodes.
Rules this made before and no longer finds are dropped; anything else in the map is left alone."""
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
    changes += [{"drop": n} for n, f in current.items() if f.get("from") == "experience" and n not in made]
    print(json.dumps(changes))


if __name__ == "__main__":
    main(sys.argv[1])

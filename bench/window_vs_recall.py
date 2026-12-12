#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0"]
# ///
"""The window's ranked part (window.rank) against plain recall (recall.recall) on bench/recall.yaml, at budgets 5, 10, 20.

    bench/window_vs_recall.py

Maps are built by recall_score.seed (the same padding, shuffle and halves); cases are scored by recall_score.measure.
Arms:
    recall          recall.recall(folder, say, said, LIMIT): what recall_score's `recall` arm sends
    recall-nosaid   the same without the earlier turns (window.rank takes only the message)
    window          window.rank(folder, say, claims=20): recall's score times salience (the same for every item here: no window state),
                    ties to the newer item, then the id; items recall gives no score fill the rest of the budget
    A/A             recall against itself, run twice: the numbers must be identical
Budget k: both rankings are deterministic sorts cut at the budget, so the first k of the 20-long list is what budget k
sends (checked for the window below). Made-up cases by the module's author; not a published benchmark."""

import statistics
import sys
import tempfile
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
import recall_score     # noqa: E402
import graphboard       # noqa: E402
import recall           # noqa: E402
import window           # noqa: E402

KS = (5, 10, 20)


def order(arm, folder, case, data):
    said = [t for _, t in case.get("said", [])]
    if arm == "window":
        got = window.rank(folder, case["say"], claims=max(KS), data=data, said=said)
        for k in KS[:-1]:       # budget k is the prefix of budget 20
            assert window.rank(folder, case["say"], claims=k, data=data, said=said) == got[:k], case["id"]
        return got
    found = recall.recall(folder, case["say"], said if arm != "recall-nosaid" else [], recall.LIMIT, data)
    return [e["id"] for e in found["items"]][:max(KS)]


def score(arm, folder, data, cases):
    return [recall_score.measure(case, order(arm, folder, case, data)) for case in cases]


def line(arm, rows):
    asked = [r for r in rows if "at" in r]
    quiet = [r["quiet"] for r in rows if "quiet" in r]
    mean = lambda k: statistics.mean(r["at"][k] for r in asked)
    return (f"{arm:14} @5 {mean(5):.2f}  @10 {mean(10):.2f}  @20 {mean(20):.2f}"
            f"  whole {sum(r['whole'] for r in asked)}/{len(asked)}"
            f"  crowded {sum(r['crowded'] for r in asked)}/{sum(r['has_crowd'] for r in asked)}"
            f"  quiet {statistics.mean(quiet) if quiet else 0:.1f}")


def differ(a, b):
    out = []
    for x, y in zip(a, b):
        if "at" in x and (x["at"] != y["at"] or x["crowded"] != y["crowded"]):
            out.append(f"{x['id']} (@5/10/20 {x['at'][5]:.2f}/{x['at'][10]:.2f}/{x['at'][20]:.2f}"
                       f" -> {y['at'][5]:.2f}/{y['at'][10]:.2f}/{y['at'][20]:.2f}"
                       f"{', crowded ' + str(x['crowded']) + '->' + str(y['crowded']) if x['crowded'] != y['crowded'] else ''})")
    return out


def main():
    bench = recall_score.load()
    count = bench["filler"]["count"]
    with tempfile.TemporaryDirectory() as tmp:
        for half in ("tune", "held"):
            root = Path(tmp) / half
            root.mkdir()
            folder = recall_score.seed(root, half, bench, count)
            (root / "graphboard.yaml").write_text(yaml.safe_dump({"recall": True}))
            data = graphboard.build(folder)
            cases = [c for c in bench["cases"] if c["half"] == half]
            print(f"\n== {half}: {len(data['items'])} items, {len(cases)} cases")
            rows = {arm: score(arm, folder, data, cases) for arm in ("recall", "recall-nosaid", "window")}
            again = score("recall", folder, data, cases)
            for arm, r in rows.items():
                print(line(arm, r))
            same = all(a == b for a, b in zip(rows["recall"], again))
            print(f"A/A recall vs recall: {'identical' if same else 'DIFFERENT'}  {line('', again).strip()}")
            for name in ("recall", "recall-nosaid"):
                diff = differ(rows[name], rows["window"])
                print(f"{name} -> window: {len(diff)} cases differ{': ' + '; '.join(diff) if diff else ''}")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Replay PET records (bench/pet_record.py) with no model: GLiNER alone, the decision model alone, and two tiers.

    python3 bench/pet_replay.py bench/data/pet

Headline set = only spans GLiNER proposed (the honest pipeline; gold spans it missed are counted as the proposer's recall
cap). Ceiling set = all spans, no `proposed` (oracle candidates). Policies are chosen on dev documents only; test is read
once. A case is right when the predicted type equals the gold type, with `none` for a span that is not an exact gold span.
Prints per-method accuracy on test and decider calls (one per span asked)."""

import json
import sys
from collections import defaultdict
from pathlib import Path

TYPES = ("Actor", "Activity", "Activity Data")


def load(d):
    gold = {g["id"]: g["gold"] for g in map(json.loads, (d / "gold.jsonl").open())}
    rows = [dict(r, exact=gold[r["id"]]) for r in map(json.loads, (d / "records.jsonl").open())]
    where = lambda i: (i.rsplit("#", 1)[0], tuple(map(int, i.rsplit("#", 1)[1].split("-"))))
    spans = defaultdict(list)
    for r in rows:
        if r["exact"] != "none":
            sent, (a, b) = where(r["id"])
            spans[sent].append((a, b, r["exact"]))
    for r in rows:   # gold of a candidate: the gold span sharing most tokens with it on the same sentence, else none
        sent, (a, b) = where(r["id"])
        shared = [(min(b, y) - max(a, x), t) for x, y, t in spans[sent] if min(b, y) > max(a, x)]
        r["gold"] = max(shared)[1] if shared else "none"
        r["span_ids"] = (sent, a, b)
    return rows, spans


def decider(r, t):
    best = max(TYPES, key=lambda k: r["answers"][k])
    return best if r["answers"][best] >= t else "none"


def gliner(r, t):
    p = r["proposed"]
    return p["label"] if p and p["score"] >= t else "none"


def tiered(r, g, t):
    p = r["proposed"]
    if p and p["score"] >= g:
        return p["label"], 0
    return decider(r, t), 1


def accuracy(rows, f):
    right = calls = 0
    for r in rows:
        out = f(r)
        label, call = out if isinstance(out, tuple) else (out, 0)
        right += label == r["gold"]; calls += call
    return right, calls


def best(rows, grid, make):
    return max(((accuracy(rows, make(*p))[0], -accuracy(rows, make(*p))[1], p) for p in grid))


def main():
    d = Path(sys.argv[1])
    rows, spans = load(d)
    split = json.loads((d / "split.json").read_text())
    for r in rows:
        r["split"] = split[r["group"]]
    props = defaultdict(list)
    for r in rows:
        if r["proposed"]:
            props[r["span_ids"][0]].append(r["span_ids"][1:])
    total = hit = 0
    for sent, gs in spans.items():
        for x, y, t in gs:
            total += 1; hit += any(min(y, b) > max(x, a) for a, b in props[sent])
    print(f"{len(rows)} candidate spans, {total} gold spans; a GLiNER span overlaps {hit} of them (proposer recall {hit / total:.3f}); "
          f"{sum(bool(r['proposed']) for r in rows)} spans proposed in all")
    ts = [x / 100 for x in range(5, 100, 5)]
    for name, keep in (("HEADLINE (proposed spans only)", lambda r: r["proposed"]), ("CEILING (oracle candidates, no `proposed`)", lambda r: True)):
        use = [r for r in rows if keep(r)]
        dev = [r for r in use if r["split"] == "dev"]; test = [r for r in use if r["split"] == "test"]
        print(f"\n== {name}: dev {len(dev)} test {len(test)}")
        methods = {"decider alone": ([(t,) for t in ts], lambda t: (lambda r: decider(r, t)))}
        if name.startswith("HEADLINE"):
            methods["GLiNER alone"] = ([(t,) for t in ts], lambda t: (lambda r: gliner(r, t)))
            methods["two tiers"] = ([(g, t) for g in ts + [1.01] for t in ts], lambda g, t: (lambda r: tiered(r, g, t)))
        for m, (grid, make) in methods.items():
            a, c, p = best(dev, grid, make)
            tr, tc = accuracy(test, make(*p))
            print(f"  {m:14} chosen on dev {p}: dev {a}/{len(dev)}; TEST {tr}/{len(test)} = {tr / len(test):.3f}, decider calls {tc}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env -S uv run --script
# /// script
# requires-python = "==3.12.*"
# dependencies = ["pyyaml"]
# ///
"""The calibration method on the decider's kept answers for pairs.yaml: lines set on one half, judged on the other.

    bench/halves.py [--cache results/resolve-cache.json]

Asks no model and writes nothing. A pair labelled unclear is shown both ways: left out, or counted as an error on
whichever side takes it (settling it is a mistake).
"""

import argparse
import json
import random
import statistics
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent)]

import calibrate
import resolve
import same

TARGETS = (0.05, 0.10, 0.20)
SIDES = (("same", "same", 1), ("new", "different", -1))     # side, the label that makes it right, sign of the score


def pairs(cache):
    """The pairs the module would ask about, each with the decider's kept probability."""
    assert resolve.WORDINGS["refer"] == same.WORDING, "the kept answers are for another wording"
    kept, out = json.loads(Path(cache).read_text()), []
    for r in resolve.load():
        if not same.likeliest({"title": r["mention"], "type": r["type"]}, [{"title": r["title"], "type": r["type"]}]):
            continue                                          # differing numbers: never asked
        state = {"stored": {"name": r["title"], "type": r["type"], "known": r["knows"]},
                 "message": r["said"], "words": r["mention"]}
        out.append({**r, "p": float(kept[f"decide|refer|{json.dumps(state, sort_keys=True)}"]["answer"]["noul"])})
    return out


def points(rows, right, sign, strict):
    return [(sign * r["p"], r["label"] == right) for r in rows if strict or r["label"] != "unclear"]


def on(test, at):
    return calibrate.bound([(s, ok) for s, ok in test if s >= at])


def said(b):
    return f"{b['errors']} wrong of {b['accepted']}, under {b['upper']:.0%}" if b["accepted"] else "none accepted"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--cache", default=HERE / "results" / "resolve-cache.json")
    parser.add_argument("--splits", type=int, default=2000)
    args = parser.parse_args()
    rows = pairs(args.cache)
    halves = {h: [r for r in rows if r["half"] == h] for h in ("set", "score")}
    print(f"{len(rows)} pairs asked: " + ", ".join(f"{len(v)} in half '{k}'" for k, v in halves.items()))
    held = [r for r in rows if same.NEW <= r["p"] <= same.SAME]
    print(f"under the shipped lines {len(held)} would be held, and so could be answered by a user: "
          + ", ".join(f"{sum(r['label'] == label for r in held)} {label}" for label in resolve.LABELS))
    print("cases beyond a line, without one error, to claim: "
          + ", ".join(f"under {t:.0%}: {calibrate.needed(t)}" for t in TARGETS))
    for strict in (False, True):
        print(f"\n=== unclear pairs {'counted as errors' if strict else 'left out'}")
        print("the shipped lines (set on half 'set', so only half 'score' is held out)")
        for side, right, sign in SIDES:
            line = same.SAME if side == "same" else -same.NEW
            for name, group in (*halves.items(), ("all", rows)):
                taken = [(s, ok) for s, ok in points(group, right, sign, strict) if s > line]
                print(f"  {side:<5} {name:<6} {said(calibrate.bound(taken))}")
        for target in TARGETS:
            print(f"target under {target:.0%}")
            for fitted, tested in (("set", "score"), ("score", "set")):
                for side, right, sign in SIDES:
                    found = calibrate.widest(points(halves[fitted], right, sign, strict), target)
                    if not found:
                        print(f"  {side:<5} fit on '{fitted}': no line, the shipped one stays")
                        continue
                    print(f"  {side:<5} fit on '{fitted}': line {sign * found['at']:.3f} ({said(found)}); "
                          f"on '{tested}': {said(on(points(halves[tested], right, sign, strict), found['at']))}")
        print(f"over {args.splits} random halves (fit on one, judged on the other)")
        for target in TARGETS:
            for side, right, sign in SIDES:
                rng, errors = random.Random(1), []
                set_ = 0
                for _ in range(args.splits):
                    mixed = rng.sample(rows, len(rows))
                    a, b = mixed[:len(rows) // 2], mixed[len(rows) // 2:]
                    found = calibrate.widest(points(a, right, sign, strict), target)
                    if found:
                        set_ += 1
                        got = on(points(b, right, sign, strict), found["at"])
                        if got["accepted"]:
                            errors.append(got["errors"] / got["accepted"])
                line = f"  {side:<5} under {target:.0%}: a line in {set_ / args.splits:.0%} of splits"
                if errors:
                    line += (f"; held-out error median {statistics.median(errors):.1%}, over the target in "
                             f"{sum(e > target for e in errors) / len(errors):.0%} of them")
                print(line)
    print("\nwhole set, target under 5%")
    for side, right, sign in SIDES:
        found = calibrate.widest(points(rows, right, sign, False), 0.05)
        print(f"  {side:<5} " + (f"line {sign * found['at']:.3f}: {said(found)} (in sample)" if found else "no line can be claimed"))


if __name__ == "__main__":
    main()

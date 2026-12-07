#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0"]
# ///
"""Score recall (recall.py) on the cases in bench/recall.yaml. No model unless --embed names a server here.

    bench/recall_score.py                      baseline, words only, words and links; both halves
    bench/recall_score.py --embed http://127.0.0.1:1234
    bench/recall_score.py --without            also: each part taken out in turn, and which cases then fail
    bench/recall_score.py --half tune --misses

recall@k: the share of a case's wanted items among the first k, averaged. whole: cases with all of them in the first
20. crowded: cases where a padding item named in `crowd` ranks above a wanted one. quiet: items sent for small talk.
block: characters in the memory block; ms: median time per call, vectors already kept."""

import argparse
import contextlib
import math
import random
import re
import statistics
import sys
import tempfile
import time
import unittest.mock
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import local    # noqa: E402
import graphboard   # noqa: E402
import recall   # noqa: E402

CASES = HERE / "recall.yaml"
SOURCE = "recalled | model | seeded for a test"


def load(path=CASES):
    return yaml.safe_load(Path(path).read_text())


def padding(spec, places, taken, count):
    """COUNT dull things on shelves and directly under the map's own places, so that size and hubs matter."""
    rng = random.Random(7)
    shelves = [{"set": f"shelf-{n}", "type": "place", "title": f"Shelf {n}", "partOf": rng.choice(places)} for n in range(1, 9)]
    out = shelves if count else []
    for n in range(count):
        title = f"{rng.choice(spec['near'])} {n}" if n % 6 == 0 else f"{rng.choice(spec['words']).title()} {rng.choice(spec['things'])} {n}"
        under = rng.choice(places) if rng.random() < 0.4 else rng.choice(shelves)["set"]
        out.append({"set": graphboard.slugify(title), "type": "thing", "title": title, "partOf": under})
    assert not {c["set"] for c in out} & taken
    return [{**c, "evidence": [SOURCE]} for c in out]


def seed(root, name, bench, count):
    """The map NAME from the cases file in a new folder under ROOT, with COUNT padding items."""
    folder = graphboard.new_client(root, name, pack=graphboard.GENERAL)
    spec, changes = bench["maps"][name], []
    for n, row in enumerate(spec["items"]):
        item, type_, title, rest = row[:4]
        evidence = SOURCE
        if len(row) > 4:                    # a note of its own, as one chat message would be
            lines = row[4] if isinstance(row[4], list) else [row[4]]
            note = f"notes/said-{n}.md"
            (folder / note).write_text("# From the user\n\n" + "\n".join(lines) + "\n")
            evidence = f'stated | {note}:L3 | "{lines[0]}"'
        changes.append({"set": item, "type": type_, "title": title, **rest, "evidence": [evidence]})
    places = [c["set"] for c in changes if c["type"] == "place"]
    changes += padding(bench["filler"], places, {c["set"] for c in changes}, count)
    random.Random(3).shuffle(changes)       # the map's order says nothing about what matters
    types = sorted({c["type"] for c in changes})
    relations = sorted({k for c in changes for k in c if k[-2:] in ("By",) or k == "needs"} - {"needs"})
    define = [{"define_type": t, "note": t} for t in types if t not in graphboard.build(folder)["style"]["types"]]
    define += [{"define_relation": r, "note": r} for r in relations]
    for step in [define + changes, *[[c] for c in spec.get("then", [])]]:
        _, problems, _ = graphboard.edit_map(folder, step)
        if problems:
            raise ValueError(f"{name}: bad seed: {problems[:3]}")
    return folder


def ranked(folder, case, data, how):
    """(item ids as sent, best first; the result)."""
    if how == "first60":                     # what the memory held before recall: the first 60 in map order
        return [i["id"] for i in data["items"][:60]], None
    found = recall.recall(folder, case["say"], [t for _, t in case.get("said", [])], recall.LIMIT, data)
    return [e["id"] for e in found["items"]], found


def measure(case, order):
    """One case's result."""
    if case.get("quiet"):
        return {"id": case["id"], "quiet": len(order)}
    at = {k: sum(m in order[:k] for m in case["must"]) / len(case["must"]) for k in (5, 10, 20, 60)}
    worst = max((order.index(m) if m in order else len(order) + 1 for m in case["must"]))
    crowded = any(n < worst for n, name in enumerate(order) for c in case.get("crowd", []) if name.startswith(c))
    return {"id": case["id"], "kind": case["kind"], "at": at, "whole": at[20] == 1, "crowded": crowded,
            "has_crowd": bool(case.get("crowd"))}


def run(folders, bench, how, half, blocks=True):
    rows = []
    for case in bench["cases"]:
        if case["half"] != half:
            continue
        folder, data = folders[half]
        start = time.perf_counter()
        order, found = ranked(folder, case, data, how)
        spent = (time.perf_counter() - start) * 1000
        said = [{"who": w, "text": t} for w, t in case.get("said", [])]
        block = 0
        if blocks:                           # the memory as the core would send it; building it takes longer than recall
            with unittest.mock.patch.object(local, "SMALL", 10 ** 9) if how == "first60" else contextlib.nullcontext():
                block = len(local.memory(folder, said, case["say"]))
        rows.append({**measure(case, order), "ms": spent, "block": block, "note": (found or {}).get("note"),
                     "order": order, "say": case["say"]})
    return rows


def summary(rows, k60=False):
    asked = [r for r in rows if "at" in r]
    quiet = [r["quiet"] for r in rows if "quiet" in r]
    mean = lambda k: statistics.mean(r["at"][k] for r in asked)
    return (f"@5 {mean(5):.2f}  @10 {mean(10):.2f}  @20 {mean(20):.2f}" + (f"  @60 {mean(60):.2f}" if k60 else "")
            + f"  whole {sum(r['at'][60 if k60 else 20] == 1 for r in asked)}/{len(asked)}"
            + f"  crowded {sum(r['crowded'] for r in asked)}/{sum(r['has_crowd'] for r in asked)}"
            + f"  quiet {statistics.mean(quiet) if quiet else 0:.1f}"
            + f"  block {statistics.median(r['block'] for r in rows):.0f}  ms {statistics.median(r['ms'] for r in rows):.0f}")


def kinds(rows):
    out = {}
    for r in rows:
        if "at" in r:
            out.setdefault(r["kind"], []).append(r["whole"])
    return "  ".join(f"{k} {sum(v)}/{len(v)}" for k, v in out.items())


# Each part of recall.py, and how to take it out.
nothing = lambda *a, **k: None
flat = type("Flat", (), {n: staticmethod(getattr(math, n)) for n in ("hypot", "sqrt")} | {"log": staticmethod(lambda x: 1)})
level = type("Level", (), {n: staticmethod(getattr(math, n)) for n in ("hypot", "log")} | {"sqrt": staticmethod(lambda x: 1)})
PARTS = {
    "links": {"spread": nothing},
    "a second step along links": {"REACH": 1},
    "hubs pass less": {"math": level},
    "history links": {"history": lambda items: []},
    "rarer words count more": {"math": flat},
    "speaker and self": {"speakers": nothing},
    "follow-up": {"followup": lambda *a: {}},
    "follow-up only when pointing": {"POINTING": re.compile("")},
    "quotes": {"quotes": lambda item: []},
    "lines beside the cited ones": {"beside": lambda *a: []},
    "partial words": {"PARTIAL": 0},
    "joined words": {"joined": lambda words: set()},
    "word endings": {"stem": lambda w: w},
}


def without(part):
    return unittest.mock.patch.multiple(recall, **PARTS[part])


def broke(before, after):
    """Cases that lose a wanted item, or gain a crowder or noise, when a part is out."""
    out = []
    for a, b in zip(before, after):
        if "at" in a:
            worse = [f"@{k}" for k in (5, 10, 20) if b["at"][k] < a["at"][k]] + (["crowded"] if b["crowded"] > a["crowded"] else [])
        else:
            worse = ["noisier"] if b["quiet"] > a["quiet"] else []
        if worse:
            out.append(f"{a['id']}({','.join(worse)})")
    return out


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--embed", help="an embeddings server on this computer")
    p.add_argument("--model", help="its model, if not the default")
    p.add_argument("--filler", type=int, help="padding items per map")
    p.add_argument("--half", choices=["tune", "held"], nargs="+", default=["tune", "held"])
    p.add_argument("--without", action="store_true")
    p.add_argument("--misses", action="store_true")
    args = p.parse_args(argv)
    bench = load()
    count = bench["filler"]["count"] if args.filler is None else args.filler
    with tempfile.TemporaryDirectory() as tmp:
        arms = [("first60", None), ("words", ["links", "speaker and self", "follow-up", "lines beside the cited ones"]),
                ("words+links", ["speaker and self", "follow-up", "lines beside the cited ones"]), ("recall", None)]
        if args.embed:
            arms += [("recall+embeddings", None), ("embeddings alone", None)]
        for half in args.half:
            root = Path(tmp) / half
            root.mkdir()
            folder = seed(root, half, bench, count)
            data = graphboard.build(folder)
            folders = {half: (folder, data)}
            print(f"\n== {half}: {len(data['items'])} items")
            kept = {}
            for arm, out in arms:
                config = {"embeddings": args.embed, **({"model": args.model} if args.model else {})} if "embed" in arm else {}
                (root / "graphboard.yaml").write_text(yaml.safe_dump({"recall": config or True}))
                with contextlib.ExitStack() as stack:
                    for part in out or []:
                        stack.enter_context(without(part))
                    if arm == "embeddings alone":
                        stack.enter_context(unittest.mock.patch.object(recall, "by_words", lambda *a, **k: {}))
                        stack.enter_context(unittest.mock.patch.object(recall, "speakers", nothing))
                        stack.enter_context(unittest.mock.patch.object(recall, "NEAREST", recall.LIMIT))
                    if config:
                        began = time.perf_counter()
                        run(folders, bench, arm, half)       # the first pass embeds the items; time the second
                        print(f"   (first pass, embedding the map: {time.perf_counter() - began:.1f} s)")
                    rows = kept[arm] = run(folders, bench, arm, half)
                print(f"{arm:18} {summary(rows, arm == 'first60')}")
                if arm == "first60":
                    print(f"{'':18} (in map order, where padding comes first; any 60 of these would give @60 about {min(1, 60 / len(data['items'])):.2f})")
                print(f"{'':18} {kinds(rows)}")
                for note in {r["note"] for r in rows if r["note"]}:
                    print("   ", note)
                if args.misses and arm != "first60":
                    for r in rows:
                        if "at" in r and (not r["whole"] or r["crowded"]):
                            print(f"    miss {r['id']}: {r['say']!r} got {r['order'][:6]}")
                        elif "quiet" in r and r["quiet"]:
                            print(f"    noise {r['id']}: {r['order'][:6]}")
            if args.without:
                (root / "graphboard.yaml").write_text("recall: true\n")
                for part in PARTS:
                    with without(part):
                        rows = run(folders, bench, "recall", half, blocks=False)
                    lost = broke(kept["recall"], rows)
                    print(f"without {part:32} {len(lost)} worse: {' '.join(lost)}")


if __name__ == "__main__":
    main()

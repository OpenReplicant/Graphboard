#!/usr/bin/env python3
"""Does same.py tell a mention of a known thing from a new thing, on Re-DocRED's mention clusters (not pairs we made up)?

    .venv-extract/bin/python bench/redocred_same.py PATH/dev_revised.json --decider http://127.0.0.1:8092 --docs 15 --seed 1

Per document, mentions of PER/ORG/LOC/MISC entities are taken in reading order. Each is put to same.py's own machinery
(`likeliest`, `ask`, the shipped lines) against the entities seen so far in that document (title = first mention, aliases =
the other names seen, known = the sentence it first appeared in). Truth is DocRED's vertexSet: the mention belongs to one
entity. The type given to same.py is the gold type, an oracle (extract.py types spans with about 96% accuracy). Reported:
by whether the surface form was seen before for that entity (an exact repeat, easy) or not (a new name for it, hard):
correct merge, wrong merge, missed link (called new), held for the user; and for first mentions, correct new, wrongly
merged, held. A string-only baseline (same normalised name) is run beside it. Answers are cached in bench/results/."""
import argparse
import json
import random
import re
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import same
from redocred import detok, norm

THINGS = {"PER", "ORG", "LOC", "MISC"}
CACHE = Path(__file__).parent / "results" / "redocred-same-cache.json"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data", type=Path); ap.add_argument("--decider", required=True)
    ap.add_argument("--docs", type=int, default=15); ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    if not a.decider.startswith(("http://127.0.0.1", "http://localhost")):
        sys.exit("the decider must be on this computer")
    docs = json.loads(a.data.read_text())
    pick = random.Random(a.seed).sample(range(len(docs)), a.docs)
    cache = json.loads(CACHE.read_text()) if CACHE.exists() else {}
    out = defaultdict(lambda: defaultdict(int)); asked = 0
    for n in pick:
        doc = docs[n]
        sents = [detok(s) for s in doc["sents"]]
        mentions = sorted(((m["sent_id"], m["pos"][0], e, m["name"], v[0]["type"]) for e, v in enumerate(doc["vertexSet"])
                           for m in v if v[0]["type"] in THINGS))
        seen = {}                                   # entity -> {"title","aliases","type","known"}
        for sid, pos, e, name, typ in mentions:
            msg = sents[sid]
            new = {"name": name, "type": typ, "title": name}
            existing = [dict(name=str(k), **v) for k, v in seen.items()]
            repeat = e in seen and norm(name) in {norm(x) for x in [seen[e]["title"], *seen[e]["aliases"]]}
            kind = ("repeat" if repeat else "new name") if e in seen else "first"
            exact = [k for k, v in seen.items() if norm(name) in {norm(x) for x in [v["title"], *v["aliases"]]}]
            base = "same" if exact else "new"
            base_ok = (base == "same" and exact[0] == e) if e in seen else base == "new"
            out[kind]["string baseline right" if base_ok else "string baseline wrong"] += 1
            best = None
            for item in same.likeliest(new, existing):
                state = {"stored": {"name": item["title"], "type": item["type"], "known": item["known"]},
                         "message": msg, "words": name}
                key = json.dumps(state, sort_keys=True)
                if key not in cache:
                    cache[key] = same.ask(a.decider.rstrip("/"), state)[0]; asked += 1
                p = cache[key]
                if best is None or p > best[0]:
                    best = (p, int(item["name"]))
            verdict = "new" if best is None else "same" if best[0] > same.SAME else "new" if best[0] < same.NEW else "ask"
            if e in seen:
                label = ("correct merge" if best and best[1] == e else "wrong merge") if verdict == "same" else \
                        "held" if verdict == "ask" else "missed link"
            else:
                label = "correct new" if verdict == "new" else "held" if verdict == "ask" else "wrongly merged"
            out[kind][label] += 1
            entry = seen.setdefault(e, {"title": name, "aliases": [], "type": typ, "known": msg})
            if norm(name) != norm(entry["title"]):
                entry["aliases"].append(name)
        CACHE.parent.mkdir(exist_ok=True); CACHE.write_text(json.dumps(cache))
        print(f"doc {n}: {len(mentions)} mentions, {asked} questions asked so far", file=sys.stderr, flush=True)
    for kind in ("first", "repeat", "new name"):
        c = out[kind]; tot = sum(v for k, v in c.items() if "baseline" not in k) 
        print(f"\n{kind} ({tot} mentions)")
        for k in sorted(c):
            print(f"   {k:24} {c[k]}")


if __name__ == "__main__":
    main()

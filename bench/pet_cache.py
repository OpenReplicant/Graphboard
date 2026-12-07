#!/usr/bin/env python3
"""Would a cache keyed by (situation, head lemma) pay off? Measured on the recorded spaCy candidates, per situation.

    python3 bench/pet_cache.py bench/data/pet-spacy

Gold stands in for what System 2 or a person would have answered, so this is the ceiling of a cache fed by correct answers.
(1) Within one document: the first occurrence of a key is held; each later occurrence takes the cached gold of the key's
    first occurrence. hit = a key was available, agree = it equals that occurrence's own gold.
(2) Dev to test: keys fitted on dev documents (majority gold, disabled if dev gold conflicts for the key); test cases that
    hit, and agreement. Reported by situation; counts only, no thresholds."""
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

d = Path(sys.argv[1])
recs = {r["id"]: r for r in map(json.loads, (d / "records.jsonl").open())}
gold = {g["id"]: g["gold"] for g in map(json.loads, (d / "gold.jsonl").open())}
split = json.loads((d / "split.json").read_text())
feats = {}
for doc in sorted({r["group"] for r in recs.values()}):
    pass
files = {}
for s in ("dev", "test"):
    p = d / "doclabel" / f"corpus-{s}.jsonl"
    if p.exists():
        for line in p.open():
            doc = json.loads(line)
            for c in doc["candidates"]:
                feats[c["id"]] = (c["situation"], c["features"]["head"])
rows = [(i, recs[i]["group"], *feats[i], gold[i]) for i in recs if i in feats]
order = {i: n for n, i in enumerate(recs)}
rows.sort(key=lambda r: order[r[0]])


def report(title, table):
    print(title)
    print(f"  {'situation':16} {'cases':>6} {'hit':>6} {'agree':>7}")
    tot = Counter()
    for sit in sorted(table):
        c = table[sit]
        print(f"  {sit:16} {c['n']:6} {c['hit']:6} {c['ok']:7}  ({c['hit'] / c['n']:.0%} hit, {c['ok'] / max(c['hit'], 1):.0%} agree)")
        tot.update(c)
    print(f"  {'ALL':16} {tot['n']:6} {tot['hit']:6} {tot['ok']:7}  ({tot['hit'] / tot['n']:.0%} hit, {tot['ok'] / max(tot['hit'], 1):.0%} agree)")


within = defaultdict(Counter); seen = {}
for i, doc, sit, head, g in rows:
    if split[doc] != "dev":
        continue
    k = (doc, sit, head); within[sit]["n"] += 1
    if k in seen:
        within[sit]["hit"] += 1; within[sit]["ok"] += seen[k] == g
    else:
        seen[k] = g
report("(1) within one document, dev documents (first occurrence held)", within)
votes = defaultdict(Counter)
for i, doc, sit, head, g in rows:
    if split[doc] == "dev":
        votes[(sit, head)][g] += 1
cache = {k: v.most_common(1)[0][0] for k, v in votes.items() if len(v) == 1}   # conflicting keys disabled
across = defaultdict(Counter)
for i, doc, sit, head, g in rows:
    if split[doc] != "test":
        continue
    across[sit]["n"] += 1
    if (sit, head) in cache:
        across[sit]["hit"] += 1; across[sit]["ok"] += cache[(sit, head)] == g
report("(2) fitted on dev, applied to test (conflicting keys disabled)", across)

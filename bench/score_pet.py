#!/usr/bin/env python3
"""Score the replay against the resolved gold ($MORPHOGEN_PRIVATE/gold.jsonl: id, group, gold). Per case, grouped by document."""
import json
import os
import sys

gold = {g["id"]: (g["group"], g["gold"]) for g in map(json.loads, open(os.path.join(os.environ["MORPHOGEN_PRIVATE"], "gold.jsonl")))}
got = {}
for line in sys.stdin:
    p = line.rstrip("\n").split("\t")
    if len(p) == 3 and p[0] in gold:
        got[p[0]] = (p[1], int(p[2]))
cases = {i: {"group": g, "accuracy": int(got[i][0] == y), "model_calls": got[i][1]} for i, (g, y) in gold.items() if i in got}
n = len(gold)
print(json.dumps({"accuracy": sum(c["accuracy"] for c in cases.values()) / n,
                  "model_calls": sum(c["model_calls"] for c in cases.values()) / n,
                  "cases_seen": len(cases), "cases_expected": n, "per_case": cases}))

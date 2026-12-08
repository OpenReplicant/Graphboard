#!/usr/bin/env python3
"""Score the replay against $MORPHOGEN_PRIVATE/gold.jsonl (id, group, gold). Per case, grouped by document."""
import json
import os
import sys

gold = {g["id"]: (g["group"], g["gold"]) for g in map(json.loads, open(os.path.join(os.environ["MORPHOGEN_PRIVATE"], "gold.jsonl")))}
got = dict(p for p in (line.rstrip("\n").split("\t") for line in sys.stdin) if len(p) == 2 and p[0] in gold)
cases = {i: {"group": g, "accuracy": int(got[i] == y)} for i, (g, y) in gold.items() if i in got}
print(json.dumps({"accuracy": sum(c["accuracy"] for c in cases.values()) / len(gold),
                  "cases_seen": len(cases), "cases_expected": len(gold), "per_case": cases}))

#!/usr/bin/env python3
"""Single-choice (types + none in one question) against the three separate questions, replayed on recorded PET spans.
Argmax of the choice probabilities, no threshold fitted, so nothing is tuned on test. Same overlap gold as pet_replay."""
import json
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pet_replay

d = Path(sys.argv[1])
rows, _ = pet_replay.load(d)
split = json.loads((d / "split.json").read_text())
choice = {c["id"]: c["probabilities"] for c in map(json.loads, (d / "choice.jsonl").open())}
for r in rows:
    r["split"] = split[r["group"]]
    p = choice[r["id"]]
    r["pick"] = max(p, key=p.get)
    r["pick"] = "none" if r["pick"] in ("none", "not_an_entity") else r["pick"]
print("options seen:", Counter(max(p, key=p.get) for p in choice.values()))
for name, keep in (("headline", lambda r: r["proposed"]), ("ceiling", lambda r: True)):
    for sp in ("dev", "test"):
        use = [r for r in rows if keep(r) and r["split"] == sp]
        one = sum(r["pick"] == r["gold"] for r in use)
        three = sum(pet_replay.decider(r, 0.5) == r["gold"] for r in use)
        print(f"{name:8} {sp:4} n={len(use):4}  single choice {one / len(use):.3f}   three questions at 0.5 {three / len(use):.3f}")

#!/usr/bin/env python3
"""`split.py OUT`: write the cell's data folders outside the repository: OUT/dev and OUT/test (gold), OUT/inputs (records)."""
import json
import sys
from pathlib import Path

data, out = Path(__file__).resolve().parent.parent / "bench/data/pet-spacy", Path(sys.argv[1]).resolve()
split = json.loads((data / "split.json").read_text())
for name in ("dev", "test", "inputs"):
    (out / name).mkdir(parents=True, exist_ok=True)
for part in ("dev", "test"):
    (out / part / "gold.jsonl").write_text("".join(
        line for line in (data / "gold.jsonl").open() if split[json.loads(line)["group"]] == part))
(out / "inputs/records.jsonl").write_text((data / "records.jsonl").read_text())

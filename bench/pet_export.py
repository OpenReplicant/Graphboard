#!/usr/bin/env python3
"""Write the three directories a Morphogen cell reads, OUTSIDE the repository, from the recorded PET data.

    python3 bench/pet_export.py bench/data/pet OUTDIR

OUTDIR/inputs/records.jsonl   headline spans only (GLiNER proposed), no gold
OUTDIR/search/gold.jsonl      resolved gold (id, group, gold) for DEV documents
OUTDIR/private/gold.jsonl     the same for TEST documents (verdicts only)
Gold is resolved with pet_replay's overlap rule. The dataset file and the unresolved gold stay out of these directories."""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pet_replay


def main():
    d, out = Path(sys.argv[1]), Path(sys.argv[2]).resolve()
    if Path(__file__).resolve().parent.parent in out.parents or out == Path(__file__).resolve().parent.parent:
        sys.exit("OUTDIR must lie outside the repository")
    rows, _ = pet_replay.load(d)
    split = json.loads((d / "split.json").read_text())
    for sub in ("inputs", "search", "private"):
        (out / sub).mkdir(parents=True, exist_ok=True)
    with (out / "inputs" / "records.jsonl").open("w") as f:
        for r in rows:
            if r["proposed"]:
                f.write(json.dumps({k: r[k] for k in ("id", "group", "text", "span", "proposed", "answers")}) + "\n")
    for sub, which in (("search", "dev"), ("private", "test")):
        with (out / sub / "gold.jsonl").open("w") as f:
            for r in rows:
                if r["proposed"] and split[r["group"]] == which:
                    f.write(json.dumps({"id": r["id"], "group": r["group"], "gold": r["gold"]}) + "\n")
    print({s: sum(1 for _ in (out / s / n).open()) for s, n in (("inputs", "records.jsonl"), ("search", "gold.jsonl"), ("private", "gold.jsonl"))})


if __name__ == "__main__":
    main()

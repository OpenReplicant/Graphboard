#!/usr/bin/env python3
"""Write labelled decisions for the harness's `cascode calibrate --decisions` from the recorded PET answers.

    python3 bench/pet_decisions.py bench/data/pet

One line per span (all candidate spans): risk `write` (a typed span would be written to the map), the decision model's best
type with its probability as `confidence` (below 0.5 it would be `none`), `label` wrong or optimal against the overlap gold,
`label_source` oracle, `group` = document. Dev documents are `train`, test documents `heldout` (the calibrator skips and
counts them). bound.json names the wording this fit is valid for."""
import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pet_replay
from pet_record import TYPES
import extract


def main():
    d = Path(sys.argv[1])
    rows, _ = pet_replay.load(d)
    split = json.loads((d / "split.json").read_text())
    out = d / "decisions"
    out.mkdir(exist_ok=True)
    with (out / "decisions.jsonl").open("w") as f:
        for r in rows:
            best = max(TYPES, key=lambda k: r["answers"][k])
            p = r["answers"][best]
            pred = best if p >= 0.5 else "none"
            f.write(json.dumps({"id": r["id"], "group": r["group"], "risk": "write", "label": "optimal" if pred == r["gold"] else "wrong",
                                "label_source": "oracle", "split": "train" if split[r["group"]] == "dev" else "heldout",
                                "scores": {"confidence": round(p, 4)}}) + "\n")
    wording = json.dumps({"form": "yes_no_per_type", "questions": {k: extract.type_question(v) for k, v in TYPES.items()}}, sort_keys=True)
    (out / "bound.json").write_text(json.dumps({
        "binding": "systemone:yes_no_per_type", "model": rows[0]["model"].rsplit("/", 1)[-1], "config_version": 1,
        "config_sha256": hashlib.sha256(wording.encode()).hexdigest(), "observer_sha256": None,
        "skill_md_sha256": hashlib.sha256(b"graphboard-pet-types-1").hexdigest()}, indent=1))
    print(sum(1 for _ in (out / "decisions.jsonl").open()), "decisions", file=sys.stderr)


if __name__ == "__main__":
    main()

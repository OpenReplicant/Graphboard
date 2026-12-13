#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0"]
# ///
"""Score the learner's picks (bench/terms.py --words, on stdin) against answers it never saw: Morphogen's scorer.

    bench/terms.py --at BOARD --learner URL --words WORDS | bench/terms_score.py [--answers FILE]
    bench/terms_score.py --export-packs DIR        the packs' own words as answers (DIR/answers.yaml), a search set

The answers are FILE, else $MORPHOGEN_PRIVATE/answers.yaml: {id: {term, match, also: [terms also right]}}, a term
written ^term when read the other way. Only the ids that have an answer are scored; the rest of the input is ignored.
Prints one JSON line: term (the share of words whose pick is the term or one in `also`, read the same way), match
(of the right picks of the term itself, the share with its match), decided (the share System 1 or 2 answered without
holding), cases_seen, cases_expected and per_case. No model and no network: the judge runs it on its own machine."""

import argparse
import json
import os
import sys
from pathlib import Path

import yaml


def right(picked, answer):
    return bool(picked) and picked in [answer["term"], *answer.get("also", [])]


def score(rows, answers):
    seen = {r["id"]: r for r in rows if r.get("id") in answers}
    per_case = {i: {"term": int(right(r.get("picked"), answers[i]))} for i, r in seen.items()}
    n = len(seen) or 1
    exact = [r for i, r in seen.items() if r.get("picked") == answers[i]["term"]]
    return {"term": round(sum(c["term"] for c in per_case.values()) / n, 4),
            "match": round(sum(r.get("picked_match") == answers[r["id"]].get("match", "exact") for r in exact)
                           / (len(exact) or 1), 4),
            "decided": round(sum(r.get("status") == "decided" for r in seen.values()) / n, 4),
            "cases_seen": len(seen), "cases_expected": len(answers), "per_case": per_case}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--answers", type=Path)
    ap.add_argument("--export-packs", type=Path, metavar="DIR")
    args = ap.parse_args()
    if args.export_packs:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import terms
        out = {f"pack:{g['kind']}:{g['word']}": {"term": g["term"], "match": g["match"]} for g in terms.gold()}
        args.export_packs.mkdir(parents=True, exist_ok=True)
        (args.export_packs / "answers.yaml").write_text(yaml.safe_dump(out, sort_keys=False))
        print(f"{len(out)} answers in {args.export_packs / 'answers.yaml'}")
        return
    path = args.answers or Path(os.environ.get("MORPHOGEN_PRIVATE", "")) / "answers.yaml"
    if not path.is_file():
        sys.exit(f"no answers at {path}: pass --answers FILE or set MORPHOGEN_PRIVATE")
    answers = yaml.safe_load(path.read_text()) or {}
    rows = []
    for line in sys.stdin:
        line = line.strip()
        if line.startswith("{"):
            rows.append(json.loads(line))
    print(json.dumps(score(rows, answers)))


if __name__ == "__main__":
    main()

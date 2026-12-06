#!/usr/bin/env python3
"""Score extract.py's stages on Re-DocRED (Tan et al., EMNLP 2022; dev_revised.json), not on text of our own.

    .venv-extract/bin/python bench/redocred.py PATH/dev_revised.json --decider http://127.0.0.1:8092 --docs 12

DocRED is Wikipedia text with entities typed PER, ORG, LOC, MISC, TIME and NUM. What is scored, per sampled document
and per gold entity (its first mention, in its own sentence):
  candidates   did the candidate list (spaCy and the regex together) contain the mention (exactly; loosely: one inside the other)?
  gate         does extract's gate pass PER/ORG/LOC/MISC and drop TIME/NUM? (a general wording, not the business one)
  type         for PER/ORG/LOC: is the best of the type questions right, and how right are the ones it would act on?
Limits to keep in mind: gold lists only some entities, so spans spaCy finds that are not in it are counted, not marked
wrong; the wording was written before seeing this data but is one wording, and the lines are the shipped ones, not
calibrated. Answers go to the results file so calibrate.py can fit lines on them."""

import argparse
import json
import random
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import extract

GATE = ("Is `words`, as used in `message`, a specific named person, organization, place, work or other thing, not a "
        "general word, a date or time, or a number? Answer no if it is a general word, a date, a time or an amount.")
TYPES = {"person": "a person",
         "organisation": "an organization such as a company, institution, team or group of people",
         "location": "a place such as a city, country, region or building"}
GOLD = {"PER": "person", "ORG": "organisation", "LOC": "location"}
THINGS = {"PER", "ORG", "LOC", "MISC"}
LINE = extract.GATE_LINE


def detok(tokens):
    text = " ".join(tokens)
    text = re.sub(r"\s+([,.;:!?%)\]])", r"\1", text)
    return re.sub(r"([(\[$£])\s+", r"\1", text).replace(" 's", "'s").replace("`` ", '"').replace(" ''", '"')


def norm(text):
    return re.sub(r"^(?:the|a|an) ", "", re.sub(r"[^a-z0-9]+", " ", text.lower()).strip())


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("data", type=Path)
    parser.add_argument("--decider", required=True)
    parser.add_argument("--docs", type=int, default=12)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--out", type=Path, default=Path(__file__).parent / "results" / "redocred.json")
    args = parser.parse_args(argv)
    if not args.decider.startswith(("http://127.0.0.1", "http://localhost")):
        sys.exit("the decider must be on this computer")
    docs = json.loads(args.data.read_text())
    sample = random.Random(args.seed).sample(range(len(docs)), args.docs)
    ask = extract.asker(args.decider.rstrip("/"))
    rows, cands = [], {"gold": 0, "exact": 0, "loose": 0, "extra": 0, "spans": 0}
    for n in sample:
        doc = docs[n]
        sents = [detok(s) for s in doc["sents"]]
        found = extract.both(sents)
        names = {norm(c) for per in found for c in per}
        for per, text in zip(found, sents):
            cands["spans"] += len(per)
        gold_names = set()
        for v in doc["vertexSet"]:
            gold_names |= {norm(m["name"]) for m in v}
            m = v[0]
            cands["gold"] += 1
            cands["exact"] += any(norm(x["name"]) in names for x in v)
            cands["loose"] += any(norm(x["name"]) in names or any(norm(x["name"]) in c or c in norm(x["name"]) for c in names if len(c) > 2) for x in v)
            message = sents[m["sent_id"]]
            gate, model = ask({"message": message, "words": m["name"]}, {"gate": GATE})
            row = {"doc": n, "span": m["name"], "gold": m["type"], "gate": gate["gate"]}
            if m["type"] in GOLD:
                row["types"], _ = ask({"message": message, "words": m["name"]},
                                      {t: extract.type_question(d) for t, d in TYPES.items()})
            rows.append(row)
            print(f"{n:3} {m['type']:4} gate {gate['gate']:.2f} {m['name'][:40]}", file=sys.stderr, flush=True)
        cands["extra"] += len({c for per in found for c in per if norm(c) not in gold_names})
    args.out.parent.mkdir(exist_ok=True)
    args.out.write_text(json.dumps({"docs": sample, "candidates": cands, "rows": rows}, indent=1))

    pos = [r for r in rows if r["gold"] in THINGS]
    neg = [r for r in rows if r["gold"] not in THINGS]
    print(f"\n{len(sample)} documents, {len(rows)} gold entities (first mention each)")
    print(f"candidates: exact {cands['exact']}/{cands['gold']}, loose {cands['loose']}/{cands['gold']}; "
          f"{cands['spans']} spans found, {cands['extra']} not in gold (gold is incomplete)")
    print(f"gate at {LINE}: passes {sum(r['gate'] >= LINE for r in pos)}/{len(pos)} things, "
          f"drops {sum(r['gate'] < LINE for r in neg)}/{len(neg)} times and numbers")
    for kind in sorted({r["gold"] for r in rows}):
        part = [r for r in rows if r["gold"] == kind]
        print(f"   {kind:4} passes {sum(r['gate'] >= LINE for r in part)}/{len(part)}")
    typed = [r for r in rows if "types" in r]
    right = [r for r in typed if GOLD[r["gold"]] == max(r["types"], key=r["types"].get)]
    print(f"type, best of three: {len(right)}/{len(typed)} right")
    for above in (0.9, 0.95, 0.99):
        sure = [r for r in typed if max(r["types"].values()) > above]
        ok = [r for r in sure if GOLD[r["gold"]] == max(r["types"], key=r["types"].get)]
        print(f"   acted on above {above}: {len(sure)}/{len(typed)}, right {len(ok)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

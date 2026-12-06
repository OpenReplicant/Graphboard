#!/usr/bin/env python3
"""Record a replayable corpus on PET (Bellan et al., business process descriptions; MIT): the decision model's answers for
EVERY candidate span, with the gold labels in a separate file the judged code never sees.

    HF_HUB_DISABLE_IMPLICIT_TOKEN=1 .venv-extract/bin/python bench/pet_record.py bench/data/pet --decider http://127.0.0.1:8092

Reads DIR/pet.parquet. Writes, in DIR: split.json (document -> dev | test, by a hash of the name, fixed before any answer
is seen), records.jsonl (id, group, text, span, GLiNER's label and score, the decider's three type answers; no gold),
gold.jsonl (id -> label; evaluator only). Candidates are GLiNER's spans (definition-style labels, floor 0.3) plus the gold
spans, so every gold span is a case; `proposed` says whether GLiNER found it, which gives the proposer's recall separately."""

import argparse
import hashlib
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import extract

TYPES = {"Actor": "a person, role, department or system that performs or takes part in a step of the process",
         "Activity": "an action or step that is carried out in the process, usually a verb phrase",
         "Activity Data": "a document, object or piece of information that an activity creates, uses or changes"}
LABELS = [f"{k.lower()}: {v}" for k, v in TYPES.items()]
NAMES = {l: k for l, k in zip(LABELS, TYPES)}


def spans(tags):
    out, start, kind = [], None, None
    for i, tag in enumerate(list(tags) + ["O"]):
        label = tag[2:] if tag[:2] in ("B-", "I-") else None
        if start is not None and (tag[:2] != "I-" or label != kind):
            if kind in TYPES:
                out.append((start, i, kind))
            start = kind = None
        if tag[:2] == "B-":
            start, kind = i, label
    return out


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("dir", type=Path)
    parser.add_argument("--decider", required=True)
    parser.add_argument("--limit", type=int, default=0, help="documents, for a trial")
    args = parser.parse_args(argv)
    if not args.decider.startswith(("http://127.0.0.1", "http://localhost")):
        sys.exit("the decider must be on this computer")
    import pyarrow.parquet as pq
    rows = pq.read_table(args.dir / "pet.parquet").to_pylist()
    split = {r["document name"]: ("dev", "test")[int(hashlib.sha256(r["document name"].encode()).hexdigest(), 16) % 2]
             for r in rows}
    (args.dir / "split.json").write_text(json.dumps(split, indent=1, sort_keys=True))
    print({k: sum(v == k for v in split.values()) for k in ("dev", "test")}, file=sys.stderr)
    ask = extract.asker(args.decider.rstrip("/"))
    propose = extract.gliner_proposer("urchade/gliner_large-v2.1", floor=0.3)
    questions = {k: extract.type_question(v) for k, v in TYPES.items()}
    out, gold, model = (args.dir / "records.jsonl").open("w"), (args.dir / "gold.jsonl").open("w"), ""
    for n, row in enumerate(rows[:args.limit or None]):
        doc, tokens, tags = row["document name"], row["tokens"], row["ner_tags"]
        sents = {}
        for i, s in enumerate(row["sentence-IDs"]):
            sents.setdefault(s, []).append(i)
        for sid, idx in sents.items():
            words = [tokens[i] for i in idx]
            text = " ".join(words)
            offsets, pos = [], 0
            for w in words:
                offsets.append((pos, pos + len(w)))
                pos += len(w) + 1
            goldspans = {(a, b): k for a, b, k in spans(tags[idx[0]:idx[-1] + 1])}
            cases = {}
            for g, k in goldspans.items():
                cases[g] = {"proposed": None, "gold": k}
            preds = _predict(propose, text, LABELS)
            for start, end, label, score in preds:
                first = next((i for i, (a, b) in enumerate(offsets) if a <= start < b), None)
                last = next((i for i, (a, b) in enumerate(offsets) if a < end <= b), None)
                if first is None or last is None:
                    continue
                key = (first, last + 1)
                c = cases.setdefault(key, {"proposed": None, "gold": "none"})
                if c["proposed"] is None or score > c["proposed"]["score"]:
                    c["proposed"] = {"label": NAMES.get(label, label), "score": round(score, 4)}
            for (a, b), c in sorted(cases.items()):
                span = " ".join(words[a:b])
                answers, model = ask({"message": text, "words": span}, questions)
                cid = f"{doc}#{sid}#{a}-{b}"
                out.write(json.dumps({"id": cid, "group": doc, "split": split[doc], "text": text, "span": span,
                                      "proposed": c["proposed"], "answers": {k: round(v, 4) for k, v in answers.items()},
                                      "model": model}) + "\n")
                gold.write(json.dumps({"id": cid, "group": doc, "gold": c["gold"]}) + "\n")
            out.flush(); gold.flush()
        print(f"{n + 1}/{len(rows)} {doc}", file=sys.stderr, flush=True)
    return 0


def _predict(propose, text, labels):
    """(start, end, label, score) per GLiNER prediction on one sentence: the model sits inside `propose`."""
    model = propose.gliner
    return [(p["start"], p["end"], p["label"], float(p["score"])) for p in model.predict_entities(text, labels, threshold=0.3)]


if __name__ == "__main__":
    sys.exit(main())

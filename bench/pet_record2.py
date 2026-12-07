#!/usr/bin/env python3
"""Record the decision model on spaCy candidates (noun chunks + verbs) over PET, gold kept apart. No GLiNER, no gold used to
build candidates.

    .venv-extract/bin/python bench/pet_record2.py bench/data/pet bench/data/pet-spacy --decider http://127.0.0.1:8092

Writes in OUT: records.jsonl (id, group, split, text, span, answers; no gold), gold.jsonl (id, group, gold: the gold span
sharing most tokens with the candidate on its sentence, else none), goldspans.jsonl (every gold span, for recall), copies split.json."""
import argparse
import json
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import extract
from pet_record import TYPES, spans


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src", type=Path); ap.add_argument("out", type=Path); ap.add_argument("--decider", required=True)
    ap.add_argument("--limit", type=int, default=0)
    a = ap.parse_args()
    if not a.decider.startswith(("http://127.0.0.1", "http://localhost")):
        sys.exit("the decider must be on this computer")
    import pyarrow.parquet as pq
    import spacy
    a.out.mkdir(exist_ok=True)
    shutil.copy(a.src / "split.json", a.out / "split.json")
    split = json.loads((a.src / "split.json").read_text())
    nlp = spacy.load("en_core_web_sm", disable=["lemmatizer", "ner"])
    ask = extract.asker(a.decider.rstrip("/"))
    questions = {k: extract.type_question(v) for k, v in TYPES.items()}
    rec, gold, gs = (a.out / "records.jsonl").open("w"), (a.out / "gold.jsonl").open("w"), (a.out / "goldspans.jsonl").open("w")
    rows = pq.read_table(a.src / "pet.parquet").to_pylist()
    for n, row in enumerate(rows[:a.limit or None]):
        doc, tokens, tags = row["document name"], row["tokens"], row["ner_tags"]
        sents = {}
        for i, s in enumerate(row["sentence-IDs"]):
            sents.setdefault(s, []).append(i)
        for sid, idx in sents.items():
            words = [tokens[i] for i in idx]
            text = " ".join(words)
            offs, pos = [], 0
            for w in words:
                offs.append((pos, pos + len(w))); pos += len(w) + 1
            gspans = spans(tags[idx[0]:idx[-1] + 1])
            for x, y, t in gspans:
                gs.write(json.dumps({"doc_id": doc, "sentence": sid, "start": x, "end": y, "type": t}) + "\n")
            parsed = nlp(text)
            found = [(c.start_char, c.end_char) for c in parsed.noun_chunks]
            found += [(t.idx, t.idx + len(t.text)) for t in parsed if t.pos_ in ("VERB", "AUX") and t.dep_ != "aux"]
            cand = set()
            for cs, ce in found:
                hit = [i for i, (p, q) in enumerate(offs) if min(q, ce) > max(p, cs)]
                if hit:
                    cand.add((hit[0], hit[-1] + 1))
            for x, y in sorted(cand):
                span = " ".join(words[x:y])
                shared = [(min(y, q) - max(x, p), t) for p, q, t in gspans if min(y, q) > max(x, p)]
                answers, model = ask({"message": text, "words": span}, questions)
                cid = f"{doc}#{sid}#{x}-{y}"
                rec.write(json.dumps({"id": cid, "group": doc, "split": split[doc], "text": text, "span": span,
                                      "answers": {k: round(v, 4) for k, v in answers.items()}, "model": model}) + "\n")
                gold.write(json.dumps({"id": cid, "group": doc, "gold": max(shared)[1] if shared else "none"}) + "\n")
            for f in (rec, gold, gs):
                f.flush()
        print(f"{n + 1}/{len(rows)} {doc}", file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()

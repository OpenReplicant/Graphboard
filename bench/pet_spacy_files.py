#!/usr/bin/env python3
"""From the recorded spaCy candidates (bench/pet_record2.py) write, for the harness (doclabel-format.md):

    .venv-extract/bin/python bench/pet_spacy_files.py bench/data/pet bench/data/pet-spacy

OUT/doclabel/corpus-{dev,test}.jsonl   candidates with `features` {kind,pos,dep,head,head_text} and `situation`
                                       ("verb" | "chunk/<dep>"), computed from the sentence only, never from gold
OUT/doclabel/gold.jsonl, ontology.json evaluator-only gold spans (doc_id,line,start,end,type)
OUT/decisions/decisions.jsonl          labelled decisions (risk write, label vs overlap gold, label_source replay, scores,
                                       group = doc, situation, id = "<doc_id>#<cand id>", split dev | heldout) + bound.json
Features are recomputed with the same spaCy rule as the recorder and checked against the recorded ids."""
import hashlib
import json
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import extract
from pet_record import TYPES


def features(nlp, words):
    """{(first token, last token + 1): features} for noun chunks and verbs of one sentence (the recorder's candidate rule)."""
    text = " ".join(words)
    offs, pos = [], 0
    for w in words:
        offs.append((pos, pos + len(w))); pos += len(w) + 1
    out = {}

    def add(cs, ce, kind, head):
        hit = [i for i, (p, q) in enumerate(offs) if min(q, ce) > max(p, cs)]
        if hit:
            out.setdefault((hit[0], hit[-1] + 1), {"kind": kind, "pos": head.pos_, "dep": head.dep_,
                                                    "head": head.lemma_.lower(), "head_text": head.text})
    doc = nlp(text)
    for c in doc.noun_chunks:
        add(c.start_char, c.end_char, "chunk", c.root)
    for t in doc:
        if t.pos_ in ("VERB", "AUX") and t.dep_ != "aux":
            add(t.idx, t.idx + len(t.text), "verb", t)
    return out


def main():
    src, out = Path(sys.argv[1]), Path(sys.argv[2])
    import spacy
    nlp = spacy.load("en_core_web_sm")   # lemmatizer needed for `head`; ner not used
    recs = [json.loads(l) for l in (out / "records.jsonl").open()]
    gold = {g["id"]: g["gold"] for g in map(json.loads, (out / "gold.jsonl").open())}
    split = json.loads((out / "split.json").read_text())
    sents = defaultdict(list)
    for r in recs:
        doc, sid, _ = r["id"].rsplit("#", 2)
        sents[(r["group"], int(sid))].append(r)
    dl = out / "doclabel"; dec = out / "decisions"
    dl.mkdir(exist_ok=True); dec.mkdir(exist_ok=True)
    (dl / "ontology.json").write_text(json.dumps({"types": TYPES}, indent=1))
    files = {s: (dl / f"corpus-{s}.jsonl").open("w") for s in ("dev", "test")}
    decisions = (dec / "decisions.jsonl").open("w")
    goldspans = defaultdict(list)
    for g in map(json.loads, (out / "goldspans.jsonl").open()):
        goldspans[(g["doc_id"], g["sentence"])].append(g)
    glines = (dl / "gold.jsonl").open("w")
    docs = defaultdict(list)
    for (doc, sid) in sorted(sents, key=lambda k: (k[0], k[1])):
        docs[doc].append(sid)
    mismatches = 0
    for doc in sorted(docs, key=lambda x: [int(p) if p.isdigit() else p for p in x.replace("-", ".").split(".")]):
        lines, cands = [], []
        for li, sid in enumerate(docs[doc]):
            rs = sents[(doc, sid)]
            words = rs[0]["text"].split(" ")
            lines.append(rs[0]["text"])
            offs, pos = [], 0
            for w in words:
                offs.append(pos); pos += len(w) + 1
            feats = features(nlp, words)
            for g in goldspans[(doc, sid)]:
                glines.write(json.dumps({"doc_id": doc, "line": li, "start": offs[g["start"]],
                                         "end": offs[g["end"] - 1] + len(words[g["end"] - 1]), "type": g["type"]}) + "\n")
            for r in sorted(rs, key=lambda r: tuple(map(int, r["id"].rsplit("#", 1)[1].split("-")))):
                a, b = map(int, r["id"].rsplit("#", 1)[1].split("-"))
                f = feats.get((a, b))
                if f is None:
                    mismatches += 1
                    continue
                situation = "verb" if f["kind"] == "verb" else f"chunk/{f['dep']}"
                cands.append({"id": r["id"], "line": li, "start": offs[a], "end": offs[b - 1] + len(words[b - 1]),
                              "text": " ".join(words[a:b]), "features": f, "situation": situation})
                best = max(TYPES, key=lambda k: r["answers"][k]); p = r["answers"][best]
                total = sum(r["answers"].values()) or 1.0
                pred = best if p >= 0.5 else "none"
                decisions.write(json.dumps({"id": f"{doc}#{r['id']}", "group": doc, "situation": situation, "risk": "write",
                                            "label": "optimal" if pred == gold[r["id"]] else "wrong", "label_source": "replay",
                                            "split": "dev" if split[doc] == "dev" else "heldout",
                                            "scores": {"confidence": round(p, 4), "p_choice": round(p / total, 4)}}) + "\n")
        files[split[doc]].write(json.dumps({"doc_id": doc, "lines": lines, "candidates": cands}) + "\n")
    for f in (*files.values(), decisions, glines):
        f.close()
    wording = json.dumps({"form": "yes_no_per_type", "questions": {k: extract.type_question(v) for k, v in TYPES.items()}}, sort_keys=True)
    (dec / "bound.json").write_text(json.dumps({
        "binding": "systemone:yes_no_per_type", "model": recs[0]["model"].rsplit("/", 1)[-1], "config_version": 1,
        "config_sha256": hashlib.sha256(wording.encode()).hexdigest(), "observer_sha256": None,
        "skill_md_sha256": hashlib.sha256(b"graphboard-pet-types-1").hexdigest()}, indent=1))
    print(f"{len(recs)} records, {mismatches} without recomputed features", file=sys.stderr)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Write the harness's doclabel input (../Dual-Process Harness/s1-specs/doclabel-format.md) from the recorded PET spans.

    python3 bench/pet_corpus.py bench/data/pet

Writes in DIR/doclabel/: ontology.json, gold.jsonl (evaluator only; the exact gold spans), and corpus-{dev,test}-{headline,
ceiling}.jsonl. HEADLINE keeps only spans GLiNER proposed, each with `proposed` {type, score, by}; CEILING keeps every span
(GLiNER's plus gold, oracle candidates) with no `proposed` anywhere. Candidates stay in document order, so neither
position nor the presence of `proposed` carries the gold."""
import json
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from pet_record import TYPES


def main():
    d = Path(sys.argv[1])
    out = d / "doclabel"
    out.mkdir(exist_ok=True)
    (out / "ontology.json").write_text(json.dumps({"types": TYPES}, indent=1))
    split = json.loads((d / "split.json").read_text())
    exact = {g["id"]: g["gold"] for g in map(json.loads, (d / "gold.jsonl").open())}
    docs = defaultdict(lambda: defaultdict(list))
    for line in open(d / "records.jsonl"):
        r = json.loads(line)
        sent, a, b = r["id"].rsplit("#", 2)[0], *map(int, r["id"].rsplit("#", 1)[1].split("-"))
        docs[r["group"]][int(r["id"].split("#")[1])].append((a, b, r))
    gold = open(out / "gold.jsonl", "w")
    files = {(s, k): open(out / f"corpus-{s}-{k}.jsonl", "w") for s in ("dev", "test") for k in ("headline", "ceiling")}
    for doc in sorted(docs, key=lambda x: [int(p) if p.isdigit() else p for p in x.replace("-", ".").split(".")]):
        sents = sorted(docs[doc])
        lines = [docs[doc][s][0][2]["text"] for s in sents]
        cands = {"headline": [], "ceiling": []}
        for li, s in enumerate(sents):
            words = lines[li].split(" ")
            offs, pos = [], 0
            for w in words:
                offs.append(pos); pos += len(w) + 1
            for a, b, r in sorted(docs[doc][s], key=lambda x: (x[0], x[1])):
                start, end = offs[a], offs[b - 1] + len(words[b - 1])
                if exact[r["id"]] != "none":
                    gold.write(json.dumps({"doc_id": doc, "line": li, "start": start, "end": end, "type": exact[r["id"]]}) + "\n")
                base = {"id": r["id"], "line": li, "start": start, "end": end, "text": lines[li][start:end]}
                cands["ceiling"].append(base)
                if r["proposed"]:
                    cands["headline"].append(dict(base, proposed={"type": r["proposed"]["label"], "score": r["proposed"]["score"], "by": "gliner-large-2.1"}))
        for k in cands:
            files[(split[doc], k)].write(json.dumps({"doc_id": doc, "lines": lines, "candidates": cands[k]}) + "\n")
    for f in [gold, *files.values()]:
        f.close()
    print({f"{s}-{k}": sum(1 for _ in open(out / f"corpus-{s}-{k}.jsonl")) for s, k in files}, file=sys.stderr)


if __name__ == "__main__":
    main()

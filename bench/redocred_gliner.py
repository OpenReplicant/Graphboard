#!/usr/bin/env python3
"""GLiNER against extract.py's stages on the same Re-DocRED documents and sentences, on CPU.

    .venv-extract/bin/python bench/redocred_gliner.py DEV_REVISED.json bench/results/redocred-40.json [--model ID]

For each gold PER/ORG/LOC entity (first mention, in its own sentence) the question is: found, and typed right?
  GLiNER      one model reads the sentence with the labels person / organization / location. Found = it predicted a
              span equal to the mention (exact, ignoring case and a leading "the"); typed right = its label matches.
  extract.py  candidates (spaCy + regex) must contain the mention, and the decision model's best type, read from the
              earlier run's results file, must match. (That run asked about the gold span itself.)
Both are scored on the same entities, one sentence at a time. Times are CPU wall time on this machine, GLiNER on CPU
only, the decision model as it was served then. Not a verdict on either: three clean labels, one corpus, one wording."""

import argparse
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import extract
import redocred

LABELS = {"person": "person", "organization": "organisation", "location": "location"}
GOLD = redocred.GOLD


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("data", type=Path)
    parser.add_argument("ours", type=Path)
    parser.add_argument("--model", default="urchade/gliner_small-v2.1")
    parser.add_argument("--threshold", type=float, default=0.5)
    args = parser.parse_args(argv)
    import torch
    torch.set_num_threads(6)
    from gliner import GLiNER
    docs = json.loads(args.data.read_text())
    ours = json.loads(args.ours.read_text())
    mine = {(r["doc"], r["span"]): r for r in ours["rows"] if "types" in r}
    t0 = time.time()
    model = GLiNER.from_pretrained(args.model)
    print(f"loaded {args.model} in {time.time() - t0:.0f} s", file=sys.stderr)
    N = redocred.norm
    n = g_found = g_right = o_found = o_right = both_found = 0
    g_time = c_time = 0.0
    cache = {}
    for d in ours["docs"]:
        doc = docs[d]
        sents = [redocred.detok(s) for s in doc["sents"]]
        t = time.time()
        cands = extract.both(sents)
        c_time += time.time() - t
        t = time.time()
        pred = [model.predict_entities(s, list(LABELS), threshold=args.threshold) for s in sents]
        g_time += time.time() - t
        for v in doc["vertexSet"]:
            m = v[0]
            if m["type"] not in GOLD or (d, m["name"]) not in mine:
                continue
            n += 1
            sid, want = m["sent_id"], GOLD[m["type"]]
            hits = [p for p in pred[sid] if N(p["text"]) == N(m["name"])]
            if hits:
                g_found += 1
                best = max(hits, key=lambda p: p["score"])
                g_right += LABELS[best["label"]] == want
            if N(m["name"]) in {N(c) for c in cands[sid]}:
                o_found += 1
                types = mine[(d, m["name"])]["types"]
                o_right += max(types, key=types.get) == want
    sents_n = sum(len(docs[d]["sents"]) for d in ours["docs"])
    print(f"{len(ours['docs'])} documents, {sents_n} sentences, {n} gold person/organisation/location entities")
    print(f"{'':12}{'found':>12}{'found+typed right':>20}{'of those found, right':>24}")
    print(f"{'GLiNER':12}{g_found:>7} {100*g_found/n:4.0f}%{g_right:>12} {100*g_right/n:4.0f}%{100*g_right/max(1,g_found):>18.0f}%")
    print(f"{'extract.py':12}{o_found:>7} {100*o_found/n:4.0f}%{o_right:>12} {100*o_right/n:4.0f}%{100*o_right/max(1,o_found):>18.0f}%")
    print(f"time: GLiNER {g_time:.1f} s for {sents_n} sentences ({1000*g_time/sents_n:.0f} ms each, CPU); "
          f"extract.py candidates {c_time:.1f} s ({1000*c_time/sents_n:.0f} ms each) plus the decision model's time on the type questions")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Two tiers on Re-DocRED: GLiNER proposes and types cheaply, the decision model checks only what GLiNER is unsure of.

    HF_HUB_DISABLE_IMPLICIT_TOKEN=1 .venv-extract/bin/python bench/redocred_tiers.py DEV.json bench/results/redocred-40.json \
        --decider http://127.0.0.1:8092

The 40 documents of the earlier run are halved and cross-fitted: lines tuned on one half (calibrate.widest, 5% error) score
the other half, both ways, and the results are pooled, so nothing is scored on what it was tuned on. Entities: gold person / organisation / location, first mention
each. GLiNER's span for an entity is its best prediction that contains or is inside the gold mention (loose, as the
comparison showed boundaries are most of the gap); the decision model is then asked about GLiNER's span, in the
sentence, for the three types. Policy: GLiNER's type is kept if its score is at or above its line; otherwise the
decision model is asked and its best type kept if it is at or above its line; otherwise the entity is left for a person.
Entities GLiNER proposes nothing for are left too (this test does not add the candidate stage back).
Arms scored on the test half: GLiNER alone; decision model alone (asked about the gold span, from the earlier run);
the two tiers."""

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import calibrate
import extract
import redocred

L = {"person": "person", "organization": "organisation", "location": "location"}
G = redocred.GOLD
TARGET = 0.05


def overlap(a, b):
    a, b = redocred.norm(a), redocred.norm(b)
    return a == b or (len(a) > 2 and len(b) > 2 and (a in b or b in a))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("data", type=Path)
    parser.add_argument("ours", type=Path)
    parser.add_argument("--decider", required=True)
    parser.add_argument("--model", default="urchade/gliner_large-v2.1")
    parser.add_argument("--target", type=float, default=TARGET, help="error the lines must keep within")
    parser.add_argument("--floor", type=float, default=0.3, help="GLiNER's own threshold")
    args = parser.parse_args(argv)
    from gliner import GLiNER
    docs = json.loads(args.data.read_text())
    ours = json.loads(args.ours.read_text())
    mine = {(r["doc"], r["span"]): r for r in ours["rows"] if "types" in r}
    model = GLiNER.from_pretrained(args.model)
    ask = extract.asker(args.decider.rstrip("/"))
    half = len(ours["docs"]) // 2
    rows = []
    for k, d in enumerate(ours["docs"]):
        sents = [redocred.detok(s) for s in docs[d]["sents"]]
        pred = [model.predict_entities(s, list(L), threshold=args.floor) for s in sents]
        for v in docs[d]["vertexSet"]:
            m = v[0]
            if m["type"] not in G or (d, m["name"]) not in mine:
                continue
            near = [p for p in pred[m["sent_id"]] if overlap(p["text"], m["name"])]
            best = max(near, key=lambda p: p["score"]) if near else None
            rows.append({"half": "tune" if k < half else "test", "doc": d, "gold": G[m["type"]], "span": m["name"],
                         "message": sents[m["sent_id"]], "gl": best, "dec": mine[(d, m["name"])]["types"]})
    cache = {}

    def decide(r):
        key = (r["doc"], r["gl"]["text"], r["message"])
        if key not in cache:
            cache[key], _ = ask({"message": r["message"], "words": r["gl"]["text"]},
                                {t: extract.type_question(dsc) for t, dsc in redocred.TYPES.items()})
        return cache[key]

    totals = {"n": 0, "gl_prop": 0, "gl_right": 0, "dec_right": 0, "auto": [], "dec": [], "left": 0, "asked": 0}
    for fold in ("a", "b"):
        tune = [r for r in rows if (r["half"] == "tune") == (fold == "a")]
        test = [r for r in rows if (r["half"] == "tune") != (fold == "a")]
        gl_pts = [(r["gl"]["score"], L[r["gl"]["label"]] == r["gold"]) for r in tune if r["gl"]]
        dec_pts = [(max(r["dec"].values()), max(r["dec"], key=r["dec"].get) == r["gold"]) for r in tune]
        g_line, d_line = calibrate.widest(gl_pts, args.target), calibrate.widest(dec_pts, args.target)
        print(f"fold {fold}: tuned on {len(tune)} entities, tested on {len(test)}; GLiNER line "
              f"{g_line and round(g_line['at'], 3)}, decision model line {d_line and round(d_line['at'], 3)}")
        gl_at = g_line["at"] if g_line else float("inf")     # no line justified: that tier accepts nothing
        dec_at = d_line["at"] if d_line else float("inf")
        if not g_line or not d_line:
            print("   no line meets the target for " + " and ".join(n for n, l in (("GLiNER", g_line), ("the decision model", d_line)) if not l))
        totals["n"] += len(test)
        for r in test:
            totals["dec_right"] += max(r["dec"], key=r["dec"].get) == r["gold"]
            if r["gl"]:
                totals["gl_prop"] += 1
                totals["gl_right"] += L[r["gl"]["label"]] == r["gold"]
            if r["gl"] and r["gl"]["score"] >= gl_at:
                totals["auto"].append(L[r["gl"]["label"]] == r["gold"])
            elif r["gl"]:
                p = decide(r)
                totals["asked"] += 3
                best = max(p, key=p.get)
                if p[best] >= dec_at:
                    totals["dec"].append(best == r["gold"])
                else:
                    totals["left"] += 1
    t = totals
    n = t["n"]
    acted = t["auto"] + t["dec"]
    print(f"\n{n} entities, pooled over the two folds (each scored by lines tuned on the other half); target error {args.target:.0%}")
    print(f"{'arm':34}{'decided':>9}{'right':>7}{'wrong':>7}{'left':>6}   decision-model questions")
    print(f"{'GLiNER alone (all it proposes)':34}{t['gl_prop']:>9}{t['gl_right']:>7}{t['gl_prop'] - t['gl_right']:>7}{n - t['gl_prop']:>6}   0")
    print(f"{'decision model alone (gold span)':34}{n:>9}{t['dec_right']:>7}{n - t['dec_right']:>7}{0:>6}   {3 * n}")
    print(f"{'two tiers':34}{len(acted):>9}{sum(acted):>7}{len(acted) - sum(acted):>7}{n - len(acted):>6}   {t['asked']}")
    print(f"   tier 1 kept {len(t['auto'])} (right {sum(t['auto'])}); the decision model decided {len(t['dec'])} "
          f"(right {sum(t['dec'])}); {t['left']} escalated and still unsure, {n - t['gl_prop']} GLiNER proposed nothing for")
    return 0


if __name__ == "__main__":
    sys.exit(main())

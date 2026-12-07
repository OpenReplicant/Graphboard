#!/usr/bin/env python3
"""Same-or-new on Re-DocRED with an embedding step before the decision model (the cheap first form of "symbols and concepts").

    .venv-extract/bin/python bench/redocred_same_embed.py PATH/dev_revised.json --decider URL --embed URL --docs 40 --seed 1

Per mention (reading order, gold types as an oracle, as redocred_same.py) the candidates are same.py's `likeliest`. For each
candidate: the decision model's p (cached from redocred_same.py) and two embedding similarities (embeddinggemma): of the names
(mention against title and aliases, best) and of the contexts (the mention's sentence against the candidate's first sentence,
each with its words marked). Policies are compared offline on the same table, thresholds fitted on one half of the documents and
scored on the other, then swapped:
  string      same normalised name = same, else new
  decider     string first, then same.py's shipped lines on the decision model's p
  embed       string first, then embedding only: same above HI, new below LO, else held
  embed+dec   string first, embedding when sure, the decision model when the embedding is unsure
Cost for fitting: wrong merge 5, missed link 2, held for a person 1."""
import argparse
import itertools
import json
import math
import random
import sys
import urllib.request
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import same
from redocred import detok, norm

THINGS = {"PER", "ORG", "LOC", "MISC"}
RES = Path(__file__).parent / "results"
EMB = RES / "redocred-embed-cache.json"
COST = {"wrong": 5, "missed": 2, "held": 1}


def embedder(url, model, cache):
    def embed(texts):
        todo = [t for t in dict.fromkeys(texts) if t not in cache]
        for i in range(0, len(todo), 32):
            batch = todo[i:i + 32]
            req = urllib.request.Request(url + "/v1/embeddings", json.dumps({"model": model, "input": batch}).encode(),
                                         {"content-type": "application/json"})
            data = json.load(urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=300))["data"]
            for t, d in zip(batch, data):
                cache[t] = d["embedding"]
        return [cache[t] for t in texts]
    return embed


def cos(a, b):
    return sum(x * y for x, y in zip(a, b)) / (math.sqrt(sum(x * x for x in a)) * math.sqrt(sum(y * y for y in b)) or 1)


def table(a, docs, decider_cache, embed):
    rows = []
    for n in a.pick:
        doc = docs[n]
        sents = [detok(s) for s in doc["sents"]]
        mentions = sorted(((m["sent_id"], m["pos"][0], e, m["name"], v[0]["type"]) for e, v in enumerate(doc["vertexSet"])
                           for m in v if v[0]["type"] in THINGS))
        seen = {}
        for sid, pos, e, name, typ in mentions:
            msg = sents[sid]
            existing = [dict(name=str(k), **v) for k, v in seen.items()]
            kind = ("repeat" if norm(name) in {norm(x) for x in [seen[e]["title"], *seen[e]["aliases"]]} else "new name") if e in seen else "first"
            cands = same.likeliest({"name": name, "type": typ, "title": name}, existing)
            texts = [name, f"{name} :: {msg}"] + [t for c in cands for t in (c["title"], *c["aliases"], f"{c['title']} :: {c['known']}")]
            vecs = dict(zip(texts, embed(texts)))
            out = []
            for c in cands:
                state = {"stored": {"name": c["title"], "type": c["type"], "known": c["known"]}, "message": msg, "words": name}
                p = decider_cache[json.dumps(state, sort_keys=True)]
                s_name = max(cos(vecs[name], vecs[t]) for t in (c["title"], *c["aliases"]))
                s_ctx = cos(vecs[f"{name} :: {msg}"], vecs[f"{c['title']} :: {c['known']}"])
                out.append({"entity": int(c["name"]), "p": p, "s": (s_name + s_ctx) / 2,
                            "exact": norm(name) in {norm(x) for x in [c["title"], *c["aliases"]]}})
            rows.append({"doc": n, "kind": kind, "entity": e if e in seen else None, "cands": out})
            entry = seen.setdefault(e, {"title": name, "aliases": [], "type": typ, "known": msg})
            if norm(name) != norm(entry["title"]):
                entry["aliases"].append(name)
    return rows


def outcome(row, verdict, item):
    """right / wrong / missed / held, from the truth of the row and a verdict (same, new, ask) naming an entity."""
    t = row["entity"]
    if verdict == "ask":
        return "held"
    if t is None:
        return "right" if verdict == "new" else "wrong"
    return "right" if verdict == "same" and item == t else "missed" if verdict == "new" else "wrong"


def policy(name, row, hi=None, lo=None, margin=0.0):
    exact = [c for c in row["cands"] if c["exact"]]
    if exact:
        return "same", exact[0]["entity"]
    if name == "string" or not row["cands"]:
        return "new", None
    best = max(row["cands"], key=lambda c: c["p"])
    shipped = ("same" if best["p"] > same.SAME else "new" if best["p"] < same.NEW else "ask", best["entity"])
    if name == "decider":
        return shipped
    ranked = sorted(row["cands"], key=lambda c: -c["s"])
    top = ranked[0]
    gap = top["s"] - (ranked[1]["s"] if len(ranked) > 1 else 0.0)
    verdict = "same" if top["s"] >= hi and gap >= margin else "new" if top["s"] < lo else "ask"
    if name == "embed":
        return verdict, top["entity"]
    return (verdict, top["entity"]) if verdict != "ask" else shipped


def score(rows, name, **kw):
    c = defaultdict(int)
    for r in rows:
        c[outcome(r, *policy(name, r, **kw))] += 1
    return c


def cost(c):
    return COST["wrong"] * c["wrong"] + COST["missed"] * c["missed"] + COST["held"] * c["held"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data", type=Path); ap.add_argument("--embed", required=True)
    ap.add_argument("--model", default="text-embedding-embeddinggemma-300m")
    ap.add_argument("--docs", type=int, default=40); ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    docs = json.loads(a.data.read_text())
    a.pick = random.Random(a.seed).sample(range(len(docs)), a.docs)
    dcache = json.loads((RES / "redocred-same-cache.json").read_text())
    ecache = json.loads(EMB.read_text()) if EMB.exists() else {}
    rows = table(a, docs, dcache, embedder(a.embed.rstrip("/"), a.model, ecache))
    EMB.write_text(json.dumps(ecache))
    half = {n: i % 2 for i, n in enumerate(a.pick)}
    grid = [(hi, lo, mg) for hi in (0.8, 0.85, 0.9, 0.93, 0.95, 0.97, 0.98, 0.99) for lo in (0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.93, 0.95)
            for mg in (0.0, 0.01, 0.02, 0.05) if lo <= hi]
    totals = defaultdict(lambda: defaultdict(int)); chosen = []
    for fit in (0, 1):
        train = [r for r in rows if half[r["doc"]] == fit]; test = [r for r in rows if half[r["doc"]] != fit]
        for name in ("string", "decider"):
            for k, v in score(test, name).items():
                totals[name][k] += v
        for name in ("embed", "embed+dec"):
            hi, lo, mg = min(grid, key=lambda g: cost(score(train, name, hi=g[0], lo=g[1], margin=g[2])))
            chosen.append((name, fit, hi, lo, mg))
            for k, v in score(test, name, hi=hi, lo=lo, margin=mg).items():
                totals[name][k] += v
    n = len(rows)
    print(f"{n} mentions; fitted on one half, scored on the other, swapped (so every mention is scored once on unseen documents)")
    print(f"{'policy':10} {'right':>6} {'wrong merge':>12} {'missed link':>12} {'held':>6}   cost(5/2/1)")
    for name in ("string", "decider", "embed", "embed+dec"):
        c = totals[name]
        print(f"{name:10} {c['right']:6} {c['wrong']:12} {c['missed']:12} {c['held']:6}   {cost(c)}")
    print("thresholds chosen:", chosen)
    for kind in ("first", "repeat", "new name"):
        sub = [r for r in rows if r["kind"] == kind]
        print(f"  {kind}: {len(sub)} mentions; hard cases are 'new name'")


if __name__ == "__main__":
    main()

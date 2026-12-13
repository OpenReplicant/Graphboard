#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0"]
# ///
"""The learner measured on held-back maps (S-255 step 5): every word of the core and the packs, with the term and
match chosen for it by hand, is put as though the word had none; what was chosen is held back and compared.

    bench/terms.py --at BOARD                           the catalog search alone: is the chosen term found?
    bench/terms.py --at BOARD --learner URL --match URL also adopt-term's pick and match-terms' match
    bench/terms.py --at BOARD --learner URL --match URL --pack business --limit 10 --out results/terms.jsonl
    bench/terms.py --at BOARD --learner URL --match URL --words WORDS [--packs] | bench/terms_score.py
                                                        held-out words: picks here, answers only with the scorer

BOARD: a board folder whose graphboard.yaml (beside it) names the Cognee holding the catalog (ontologies load).
found@1 / found@k: the share of words whose chosen term is the first, or among the first k, the search returns: the
learner can pick only what is found. term: the share whose pick is the chosen term, read the same way (a reversed
property counts only reversed); same: the share whose pick is that term or one a bridge makes equivalent to it
(owl:equivalentClass, owl:equivalentProperty, skos:exactMatch: gist:Person for foaf:Person); match: of those, the share with the chosen match too; decided: the share the
service answered without holding; none: the share it said none fits. Nothing is learned from the bench: no outcome
is sent."""

import argparse
import json
import sys
import time
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import graphboard   # noqa: E402
import learner      # noqa: E402
import ontologies   # noqa: E402


def gold(only_pack=None):
    """[{word, kind, term, match, note, labels, pack, ontologies}]: every word with a term, the core first."""
    default = ontologies.manifest()["default"]
    cards = [("core", graphboard.CORE)] + sorted((p.parent.name, p) for p in graphboard.PACKS.glob("*/pack.yaml"))
    out, seen = [], set()
    for pack, path in cards:
        card = yaml.safe_load(path.read_text()) or {}
        chosen = list(dict.fromkeys([*default, *graphboard.many(card.get("ontologies"))]))
        for kind, key in (("type", "types"), ("relation", "relations")):
            for word, spec in (card.get(key) or {}).items() if isinstance(card.get(key), dict) else ():
                if not isinstance(spec, dict) or not spec.get("term") or (kind, word) in seen:
                    continue
                seen.add((kind, word))
                out.append({"word": word, "kind": kind, "term": str(spec["term"]), "match": spec.get("match", "exact"),
                            "note": spec.get("note", ""), "labels": spec.get("labels"), "pack": pack, "ontologies": chosen})
    return [g for g in out if only_pack in (None, g["pack"])]


def held_out(path, only_pack=None):
    """The held-out words in PATH (YAML: [{id, word, kind, pack, note}]), with no answers: those stay with the scorer
    (bench/terms_score.py). Each is searched in the default ontologies and its pack's, as a pack's own word is."""
    default = ontologies.manifest()["default"]
    out = []
    for w in yaml.safe_load(Path(path).read_text()) or []:
        card = graphboard.PACKS / w["pack"] / "pack.yaml"
        named = graphboard.many((yaml.safe_load(card.read_text()) or {}).get("ontologies")) if card.exists() else []
        out.append({**w, "labels": w.get("labels"), "ontologies": list(dict.fromkeys([*default, *named]))})
    return [w for w in out if only_pack in (None, w["pack"])]


def pick(g, at, top, url, match_url=None):
    """What the search finds for G, and, with URL, what adopt-term picks from it and match-terms (MATCH_URL) says of
    how near the word is to it."""
    t0 = time.time()
    found = learner.candidates(learner.query(g["word"], g["kind"], g["note"], g["labels"]), g["kind"], g["ontologies"], at, top)
    row = {"found": [t["term"] for t in found], "search_s": round(time.time() - t0, 2)}
    if url:
        t0 = time.time()
        urls = {"adopt-term": url.rstrip("/"), "match-terms": match_url.rstrip("/")}
        chosen, status, got, near = learner.pick(urls, g["word"], g["kind"], g["note"], g["labels"], found, (),
                                                 g["pack"], group="bench-terms")
        chosen = chosen or {}
        row.update(status=status, actor=got.get("actor"), action=got.get("action"),
                   picked=chosen.get("term"), picked_match=chosen.get("match", "exact") if chosen else None,
                   confidence=got.get("confidence"), decide_s=round(time.time() - t0, 2),
                   **({"match_actor": near.get("actor"), "match_action": near.get("action"),
                       "match_confidence": near.get("confidence")} if near else {}))
    return row


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--at", type=Path, required=True)
    ap.add_argument("--learner", help="adopt-term's decision service, e.g. http://127.0.0.1:8098")
    ap.add_argument("--match", help="match-terms' decision service, e.g. http://127.0.0.1:8099 (with --learner)")
    ap.add_argument("--top", type=int, default=learner.TOP)
    ap.add_argument("--words", type=Path, help="held-out words (no answers): print one JSON line per word, for "
                                               "bench/terms_score.py")
    ap.add_argument("--packs", action="store_true", help="with --words: the packs' own words too, as pack:KIND:WORD")
    ap.add_argument("--pack")
    ap.add_argument("--limit", type=int)
    ap.add_argument("--out", type=Path)
    args = ap.parse_args()
    if bool(args.learner) != bool(args.match):
        ap.error("--learner and --match go together: the term's pick, then how near the word is to it")
    if args.words:
        words = held_out(args.words, args.pack)
        if args.packs:
            words += [{**g, "id": f"pack:{g['kind']}:{g['word']}"} for g in gold(args.pack)]
        for g in words[:args.limit]:
            print(json.dumps({"id": g["id"], "word": g["word"], "kind": g["kind"], "pack": g["pack"],
                              **pick(g, args.at, args.top, args.learner, args.match)}), flush=True)
        print(f"done: {len(words[:args.limit])} words")   # a closing line, so no result is taken as the run's own report
        return
    rows = []
    for g in gold(args.pack)[:args.limit]:
        row = {**{k: g[k] for k in ("word", "kind", "pack", "term", "match")}, **pick(g, args.at, args.top, args.learner, args.match)}
        wanted = g["term"].lstrip("^")
        row["rank"] = row["found"].index(wanted) + 1 if wanted in row["found"] else None
        if args.learner:
            row["same"] = equivalent(row["picked"], g["term"], args.at)
        rows.append(row)
        print(json.dumps(row), file=sys.stderr)
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text("".join(json.dumps(r) + "\n" for r in rows))
    print(json.dumps(score(rows, args.top), indent=1))


SAME = {"owl:equivalentClass", "owl:equivalentProperty", "skos:exactMatch"}


def equivalent(picked, term, at):
    """PICKED is TERM, or a bridge makes it equivalent (read the same way)."""
    if not picked or picked.startswith("^") != term.startswith("^"):
        return False
    a, b = picked.lstrip("^"), term.lstrip("^")
    return a == b or any(m["predicate"] in SAME and m["term"] == b for m in ontologies.mapped(a, at))


def score(rows, top):
    n = len(rows) or 1
    out = {"words": len(rows), "found@1": round(sum(r["rank"] == 1 for r in rows) / n, 3),
           f"found@{top}": round(sum(r["rank"] is not None for r in rows) / n, 3)}
    asked = [r for r in rows if "status" in r]
    if asked:
        right = [r for r in asked if r["picked"] == r["term"]]
        out.update({"term": round(len(right) / len(asked), 3),
                    "same": round(sum(bool(r.get("same")) for r in asked) / len(asked), 3),
                    "term_when_found": round(len(right) / (sum(r["rank"] is not None for r in asked) or 1), 3),
                    "match": round(sum(r["picked_match"] == r["match"] for r in right) / (len(right) or 1), 3),
                    "decided": round(sum(r["status"] == "decided" for r in asked) / len(asked), 3),
                    "term_when_decided": round(sum(r["picked"] == r["term"] for r in asked if r["status"] == "decided")
                                               / (sum(r["status"] == "decided" for r in asked) or 1), 3),
                    "none": round(sum(r["action"] == "none_fits" for r in asked) / len(asked), 3)})
    return out


if __name__ == "__main__":
    main()

"""LongMemEval, stage 1 of docs/recall-plan.md: does recall find the evidence? No model.

Each question's chat history (its haystack sessions) becomes a board in memory, one item per session whose quotes are
the session's turns; recall.recall ranks the sessions for the question. Scored against the benchmark's own labels
(answer_session_ids): recall_any@k (at least one evidence session in the first k) and recall_all@k (all of them).
Abstention questions (ids ending _abs) are left out, as their evidence is for a question that cannot be answered.

The baseline is plain BM25 over the same session text (k1 1.2, b 0.75, the same words recall splits), so the graph has
to beat retrieval with no graph (recall-plan "Baselines", 3). Data, git-ignored (MIT, xiaowu0162/longmemeval-cleaned):

    bench/data/longmemeval/longmemeval_s_cleaned.json   (277 MB; 500 questions, about 48 sessions each)
    bench/data/longmemeval/longmemeval_oracle.json      (15 MB; the evidence sessions only)

    uv run --offline --no-project --python 3.12 --with pyyaml --with networkx==3.7 --with rdflib==7.6.0 \\
        --with mcp==2.3.0 python bench/longmemeval.py [--file s|oracle] [--limit N] [--json OUT]
"""

import argparse
import json
import math
import statistics
import sys
import tempfile
import time
from collections import Counter, defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import recall   # noqa: E402

DATA = HERE / "data" / "longmemeval"
FILES = {"s": "longmemeval_s_cleaned.json", "oracle": "longmemeval_oracle.json"}
KS = (1, 3, 5, 10)


def items_of(question):
    """One item per session: its turns are what was written (quotes), its date the title."""
    out = []
    for sid, date, turns in zip(question["haystack_session_ids"], question["haystack_dates"], question["haystack_sessions"]):
        out.append({"id": sid, "title": f"session {date}", "type": "topic", "fields": {}, "rel": {}, "was": [],
                    "evidence": [{"quote": t["content"], "trust": "stated", "source": "longmemeval"} for t in turns]})
    return out


def by_recall(folder, question, items):
    found = recall.recall(folder, question["question"], limit=len(items), data={"items": items})
    ranked = [e["id"] for e in found["items"]]
    return ranked + [i["id"] for i in items if i["id"] not in set(ranked)]    # unscored sessions last, in history order


def by_bm25(question, items, k1=1.2, b=0.75):
    docs = {i["id"]: [recall.stem(w) for e in i["evidence"] for w in recall.split(e["quote"])] for i in items}
    df = Counter(w for words in docs.values() for w in set(words))
    n, avg = len(docs), statistics.mean(len(d) for d in docs.values()) or 1
    query = [recall.stem(w) for w in recall.asked(question["question"])]
    scores = {}
    for sid, words in docs.items():
        tf, score = Counter(words), 0.0
        for w in query:
            if tf[w]:
                idf = math.log(1 + (n - df[w] + 0.5) / (df[w] + 0.5))
                score += idf * tf[w] * (k1 + 1) / (tf[w] + k1 * (1 - b + b * len(words) / avg))
        scores[sid] = score
    return sorted(scores, key=lambda s: (-scores[s], list(docs).index(s)))


def scored(ranked, evidence):
    return {f"{kind}@{k}": float(test(e in ranked[:k] for e in evidence))
            for k in KS for kind, test in (("any", any), ("all", all))}


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--file", choices=FILES, default="s")
    p.add_argument("--limit", type=int, default=0, help="only the first N questions (0: all)")
    p.add_argument("--json", help="write each question's ranks and scores here")
    a = p.parse_args(argv)
    questions = json.loads((DATA / FILES[a.file]).read_text())
    questions = [q for q in questions if not q["question_id"].endswith("_abs")]
    questions = questions[:a.limit] if a.limit else questions
    rows, totals, kinds = [], defaultdict(list), defaultdict(lambda: defaultdict(list))
    started = time.time()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp) / "board"            # recall reads settings beside the board: none here, so words only
        folder.mkdir()
        for q in questions:
            items = items_of(q)
            row = {"question_id": q["question_id"], "type": q["question_type"], "evidence": q["answer_session_ids"]}
            for arm, rank in (("recall", lambda: by_recall(folder, q, items)), ("bm25", lambda: by_bm25(q, items))):
                ranked = rank()
                row[arm] = {"top10": ranked[:10], **scored(ranked, q["answer_session_ids"])}
                for key, value in scored(ranked, q["answer_session_ids"]).items():
                    totals[(arm, key)].append(value)
                    kinds[q["question_type"]][(arm, key)].append(value)
            rows.append(row)
    seconds = time.time() - started
    print(f"LongMemEval {a.file}: {len(rows)} questions (abstention left out), {seconds:.0f} s, no model\n")
    keys = [f"{kind}@{k}" for kind in ("any", "all") for k in KS]
    print("| arm | " + " | ".join(keys) + " |\n|---|" + "---|" * len(keys))
    for arm in ("recall", "bm25"):
        print(f"| {arm} | " + " | ".join(f"{statistics.mean(totals[(arm, k)]):.3f}" for k in keys) + " |")
    print("\nBy question type, any@5 (recall / bm25):")
    for kind, vals in sorted(kinds.items()):
        print(f"  {kind:28} n={len(vals[('recall', 'any@5')]):3}  {statistics.mean(vals[('recall', 'any@5')]):.3f} / "
              f"{statistics.mean(vals[('bm25', 'any@5')]):.3f}")
    if a.json:
        Path(a.json).write_text(json.dumps(rows, indent=1))


if __name__ == "__main__":
    main()

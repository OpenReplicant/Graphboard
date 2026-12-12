"""LongMemEval, stages 2 and 4 of docs/recall-plan.md: with the sessions an arm hands over, does the model answer right?

Arms, one answering model for all (recall-plan "Baselines"):
    none     the question alone (a floor: how much the benchmark needs memory)
    oracle   the evidence sessions only (the benchmark's labels; a ceiling for retrieval)
    recall   the first K sessions graphboard's recall ranks (bench/longmemeval.py)
    bm25     the first K sessions plain BM25 ranks (retrieval with no graph)

The prompt is LongMemEval's own (src/generation/run_generation.py: natural-language sessions sorted by date, "Answer step
by step"); the verdict uses its own judge prompts (src/evaluation/evaluate_qa.py, abstention included). The paper's
judge is GPT-4o; here judge and answerer are free NVIDIA NIM models through Substrate's gateway (caller
graphboard:bench), so the numbers are not comparable with published ones: compare the arms with each other.

A sample is chosen by sha256 of the question id within each question type (the same questions every run), and every
answer and verdict is kept in OUT (JSON lines), so a rerun resumes. Needs GRAPHBOARD_BENCH_KEY (the gateway key; never
printed) and the gateway at GATEWAY (default http://127.0.0.1:8090).

    uv run --offline --no-project --python 3.12 --with pyyaml --with networkx==3.7 --with rdflib==7.6.0 \\
        --with mcp==2.3.0 python bench/longmemeval_answer.py --per-type 10 --out bench/data/longmemeval/answers.jsonl
"""

import argparse
import hashlib
import json
import os
import statistics
import sys
import tempfile
import time
import urllib.error
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import longmemeval as lme   # noqa: E402

ARMS = ("none", "oracle", "recall", "bm25")
ANSWER = ("I will give you several history chats between you and a user. Please answer the question based on the relevant "
          "chat history. Answer the question step by step: first extract all the relevant information, and then reason "
          "over the information to get the answer.\n\n\nHistory Chats:\n\n{}\n\nCurrent Date: {}\nQuestion: {}\n"
          "Answer (step by step):")
NONE = "Current Date: {}\nQuestion: {}\nAnswer (step by step):"
CHECK = ("I will give you a question, a correct answer, and a response from a model. Please answer yes if the response "
         "contains the correct answer. Otherwise, answer no. If the response is equivalent to the correct answer or contains "
         "all the intermediate steps to get the correct answer, you should also answer yes. If the response only contains a "
         "subset of the information required by the answer, answer no. ")
JUDGE = {
    "plain": CHECK + "\n\nQuestion: {}\n\nCorrect Answer: {}\n\nModel Response: {}\n\nIs the model response correct? Answer yes or no only.",
    "temporal-reasoning": CHECK + "In addition, do not penalize off-by-one errors for the number of days. If the question asks "
        "for the number of days/weeks/months, etc., and the model makes off-by-one errors (e.g., predicting 19 days when the "
        "answer is 18), the model's response is still correct. \n\nQuestion: {}\n\nCorrect Answer: {}\n\nModel Response: {}\n\n"
        "Is the model response correct? Answer yes or no only.",
    "knowledge-update": "I will give you a question, a correct answer, and a response from a model. Please answer yes if the "
        "response contains the correct answer. Otherwise, answer no. If the response contains some previous information along "
        "with an updated answer, the response should be considered as correct as long as the updated answer is the required "
        "answer.\n\nQuestion: {}\n\nCorrect Answer: {}\n\nModel Response: {}\n\nIs the model response correct? Answer yes or no only.",
    "single-session-preference": "I will give you a question, a rubric for desired personalized response, and a response from "
        "a model. Please answer yes if the response satisfies the desired response. Otherwise, answer no. The model does not "
        "need to reflect all the points in the rubric. The response is correct as long as it recalls and utilizes the user's "
        "personal information correctly.\n\nQuestion: {}\n\nRubric: {}\n\nModel Response: {}\n\nIs the model response correct? "
        "Answer yes or no only.",
    "abstention": "I will give you an unanswerable question, an explanation, and a response from a model. Please answer yes if "
        "the model correctly identifies the question as unanswerable. The model could say that the information is incomplete, "
        "or some other information is given but the asked information is not.\n\nQuestion: {}\n\nExplanation: {}\n\nModel "
        "Response: {}\n\nDoes the model correctly identify the question as unanswerable? Answer yes or no only.",
}


def judge_prompt(q, response):
    kind = ("abstention" if q["question_id"].endswith("_abs") else
            q["question_type"] if q["question_type"] in JUDGE else "plain")
    return JUDGE[kind].format(q["question"], q["answer"], response)


def chat(gateway, key, model, prompt, max_tokens):
    body = json.dumps({"model": model, "messages": [{"role": "user", "content": prompt}], "max_tokens": max_tokens,
                       "temperature": 0}).encode()
    for attempt in range(8):
        req = urllib.request.Request(f"{gateway}/v1/chat/completions", body,
                                     {"Content-Type": "application/json", "x-bf-vk": key, "Authorization": f"Bearer {key}"})
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                choice = json.load(r)["choices"][0]
                text = (choice["message"].get("content") or "").strip()
                if not text:                       # a reasoning model can spend the whole budget before answering
                    raise RuntimeError(f"empty reply (finish_reason {choice.get('finish_reason')})")
                return text
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or attempt == 7:
                raise RuntimeError(f"HTTP {e.code}: {e.read()[:300]!r}")
        except (urllib.error.URLError, TimeoutError) as e:
            if attempt == 7:
                raise RuntimeError(str(e))
        time.sleep(min(60, 5 * 2 ** attempt))


def history(q, ids):
    """LongMemEval's history string: the chosen sessions, oldest first, both sides of each turn."""
    by = {sid: (date, turns) for sid, date, turns in zip(q["haystack_session_ids"], q["haystack_dates"], q["haystack_sessions"])}
    chosen = sorted((by[s] for s in ids if s in by), key=lambda p: p[0])
    out = ""
    for n, (date, turns) in enumerate(chosen, 1):
        content = "".join(f"\n\n{t['role']}: {t['content'].strip()}" for t in turns)
        out += f"\n### Session {n}:\nSession Date: {date}\nSession Content:\n{content}\n"
    return out


def sample(questions, per_type):
    groups = defaultdict(list)
    for q in questions:
        groups[q["question_type"]].append(q)
    out = []
    for kind in sorted(groups):
        out += sorted(groups[kind], key=lambda q: hashlib.sha256(q["question_id"].encode()).hexdigest())[:per_type]
    return out


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--per-type", type=int, default=10)
    p.add_argument("--k", type=int, default=5, help="sessions an arm hands over")
    p.add_argument("--arms", default=",".join(ARMS))
    p.add_argument("--model", default="nim/z-ai/glm-5.3-flash", help="the answering model, as the gateway names it")
    p.add_argument("--judge", default="nim/z-ai/glm-5.3-flash")
    p.add_argument("--workers", type=int, default=3)
    p.add_argument("--out", required=True)
    a = p.parse_args(argv)
    key = os.environ.get("GRAPHBOARD_BENCH_KEY") or sys.exit("GRAPHBOARD_BENCH_KEY is not set")
    gateway = os.environ.get("GATEWAY", "http://127.0.0.1:8090")
    arms = a.arms.split(",")
    questions = sample(json.loads((lme.DATA / lme.FILES["s"]).read_text()), a.per_type)
    out = Path(a.out)
    done = {(r["question_id"], r["arm"]) for r in map(json.loads, out.read_text().splitlines())} if out.exists() else set()
    tmp = tempfile.TemporaryDirectory()
    folder = Path(tmp.name) / "board"
    folder.mkdir()

    def work(q, arm):
        if arm == "none":
            prompt = NONE.format(q["question_date"], q["question"])
            ids = []
        else:
            items = lme.items_of(q)
            ids = (q["answer_session_ids"] if arm == "oracle" else
                   lme.by_recall(folder, q, items)[:a.k] if arm == "recall" else lme.by_bm25(q, items)[:a.k])
            prompt = ANSWER.format(history(q, ids), q["question_date"], q["question"])
        started = time.time()
        try:
            response = chat(gateway, key, a.model, prompt, 8192)
            verdict = chat(gateway, key, a.judge, judge_prompt(q, response), 2048)
            right = verdict.lower().strip().strip("*.").split()[-1:] == ["yes"] or verdict.lower().startswith("yes")
            error = None
        except RuntimeError as e:
            response, verdict, right, error = "", "", None, str(e)[:300]
        return {"question_id": q["question_id"], "type": q["question_type"], "abstention": q["question_id"].endswith("_abs"),
                "arm": arm, "sessions": ids, "evidence_in": bool(set(ids) & set(q["answer_session_ids"])),
                "prompt_chars": len(prompt), "response": response, "verdict": verdict, "right": right, "error": error,
                "model": a.model, "judge": a.judge, "seconds": round(time.time() - started, 1)}

    todo = [(q, arm) for q in questions for arm in arms if (q["question_id"], arm) not in done]
    print(f"{len(questions)} questions x {len(arms)} arms; {len(todo)} to run", file=sys.stderr)
    with ThreadPoolExecutor(a.workers) as pool, out.open("a") as f:
        for n, row in enumerate(pool.map(lambda t: work(*t), todo), 1):
            f.write(json.dumps(row) + "\n")
            f.flush()
            if n % 10 == 0:
                print(f"  {n}/{len(todo)}", file=sys.stderr)
    tmp.cleanup()
    report(out, arms)


def report(out, arms):
    rows = [json.loads(l) for l in Path(out).read_text().splitlines()]
    ok = [r for r in rows if r["right"] is not None]
    print(f"{len(ok)} judged answers ({len(rows) - len(ok)} errors); answerer {rows[0]['model']}, judge {rows[0]['judge']}\n")
    kinds = sorted({r["type"] for r in ok})
    print("| arm | all | " + " | ".join(kinds) + " | prompt chars (median) |\n|---|---|" + "---|" * len(kinds) + "---|")
    for arm in arms:
        mine = [r for r in ok if r["arm"] == arm]
        if not mine:
            continue
        cell = lambda rs: f"{statistics.mean(r['right'] for r in rs):.2f} ({len(rs)})" if rs else "-"
        print(f"| {arm} | {cell(mine)} | " + " | ".join(cell([r for r in mine if r['type'] == k]) for k in kinds)
              + f" | {statistics.median(r['prompt_chars'] for r in mine):.0f} |")


if __name__ == "__main__":
    main()

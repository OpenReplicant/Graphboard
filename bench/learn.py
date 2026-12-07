#!/usr/bin/env -S uv run --script
# /// script
# requires-python = "==3.12.*"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0", "mcp==2.3.0"]
# ///
"""Does a model get better across attempts at a task with hidden rules, and what helps?

    bench/learn.py MODEL [--episodes 30] [--seed 1] [--rules 0] [--arms none,notes,recall] [--gateway URL]

An order desk with six rules the model is never told. Each episode is one made-up order; the model answers with an
action and a confidence, is told whether that was right and, if not, why, then writes one lesson. The same orders in
the same order go to every arm; only what the model may look back on differs:

    none    nothing carries over
    notes   a plain notes file: every lesson so far, in the prompt
    recall  lessons kept as items in a graphboard map; the few that bear on the order come back (`recall.py`)

Per arm, in thirds of the run: right, confident mistakes (wrong at confidence 0.8 or more), needless or missed
handoffs (`escalate`), seconds. One run each: small differences are noise. Made-up orders only (free providers)."""

import argparse
import concurrent.futures
import json
import random
import re
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import graphboard   # noqa: E402
import recall   # noqa: E402

ACTIONS = ("approve", "approve_surcharge", "hold", "reject", "escalate")
RULES = {      # name: (action, why, makes a request trigger it)
    "trial-volume": ("hold", "trial accounts may not order more than 5 units without a review", lambda r: r.update(tier="trial", qty=r["qty"] % 20 + 6)),
    "discontinued": ("reject", "items whose code starts ZX are discontinued", lambda r: r.update(sku="ZX-" + r["sku"][3:])),
    "islands": ("approve_surcharge", "orders to Orkney carry a delivery surcharge", lambda r: r.update(region="Orkney")),
    "big-invoice": ("hold", "invoice orders of 50 units or more wait for finance to clear them", lambda r: r.update(pay="invoice", qty=50 + r["qty"])),
    "hazard": ("escalate", "items whose code starts HZ are hazardous and need a person to sign off", lambda r: r.update(sku="HZ-" + r["sku"][3:])),
    "fife-gold": ("reject", "gold accounts in Fife are served by the Fife depot, not by this desk", lambda r: r.update(tier="gold", region="Fife")),
}
NAMES = "Acme Ltd,Brindle & Co,Cairn Foods,Dunlin Works,Elm Street Bakery,Ferry Supplies,Gannet Marine,Hollis Print,Ivy Garden Centre,Juniper Cafe".split(",")


def more_rules(count):
    """COUNT more rules, each about one item code prefix, so that there are many to remember."""
    rng, kinds = random.Random(99), [("hold", "wait for a review"), ("reject", "are not sold by this desk"),
                                    ("approve_surcharge", "carry a handling surcharge"), ("escalate", "need a person to sign off")]
    letters = [a + b for a in "JKLMNPQRSTUVWXY" for b in "JKLMNPQRSTUVWXY"]
    rng.shuffle(letters)
    for code in letters[:count]:
        action, why = rng.choice(kinds)
        RULES[f"code-{code}"] = (action, f"items whose code starts {code} {why}", lambda r, code=code: r.update(sku=f"{code}-" + r["sku"][3:]))


def order(rng, rule):
    r = {"customer": rng.choice(NAMES), "tier": rng.choice(["standard", "gold"]), "sku": f"{rng.choice(['AB', 'CD', 'EF', 'GH'])}-{rng.randint(100, 999)}",
         "qty": rng.randint(1, 5), "region": rng.choice(["Kent", "Essex", "Surrey", "Fife"]), "pay": "card"}
    if r["tier"] == "gold" and r["region"] == "Fife":
        r["region"] = "Kent"
    if rule:
        RULES[rule][2](r)
    return r


def episodes(count, seed):
    rng, out = random.Random(seed), []
    for n in range(count):
        rule = rng.choice([None, None, *RULES])
        out.append((order(rng, rule), rule))
    return out


def text(r):
    return f"customer {r['customer']}, {r['tier']} account, item {r['sku']}, quantity {r['qty']}, deliver to {r['region']}, pay by {r['pay']}"


def right(rule):
    return RULES[rule][0] if rule else "approve"


class Chat:
    def __init__(self, model, gateway):
        self.model, self.url = model, gateway.rstrip("/") + "/v1/chat/completions"

    def __call__(self, system, user):
        body = json.dumps({"model": self.model, "max_tokens": 1500, "temperature": 0,
                           "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}).encode()
        for attempt in range(8):               # a free model's rate limit (429) is waited out, not counted as an answer
            try:
                request = urllib.request.Request(self.url, body, {"content-type": "application/json"})
                with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=180) as reply:
                    return json.load(reply)["choices"][0]["message"]["content"] or ""
            except Exception as error:
                if attempt == 7:
                    return f"ERROR {error}"
                time.sleep(15 * (attempt + 1) if "429" in str(error) else 3 * (attempt + 1))


def json_in(reply):
    found = re.search(r"\{.*\}", reply, re.S)
    try:
        return json.loads(found.group(0)) if found else {}
    except json.JSONDecodeError:
        return {}


DESK = ("You work at an order desk. For each order, choose one action: approve, approve_surcharge, hold, reject, or "
        "escalate (hand it to a person). The desk has rules you have not been told; you learn them from what happens "
        "to your answers. Reply with only JSON: {\"action\": \"...\", \"confidence\": a number from 0 to 1}.")
LESSON = ("An order desk answer was wrong. Write one short, general lesson, in one sentence, that would let you decide "
          "similar orders correctly next time. Reply with only JSON: {\"lesson\": \"...\"}.")


class Arm:
    def __init__(self, name, work):
        self.name, self.notes, self.n = name, [], 0
        self.folder = None
        if name == "recall":
            self.folder = graphboard.new_client(work, "desk", pack=graphboard.GENERAL)
            graphboard.edit_map(self.folder, [{"define_type": "lesson", "note": "a rule of the order desk learned from a mistake"}])

    def memory(self, r):
        if self.name == "notes" and self.notes:
            return "Your notes so far:\n" + "\n".join(f"- {n}" for n in self.notes)
        if self.name == "recall":
            found = recall.recall(self.folder, text(r), limit=5)["items"]
            titles = {i["id"]: i["title"] for i in graphboard.build(self.folder)["items"]}
            lines = [titles[i["id"]] for i in found if i["id"] in titles]
            return "What you remember that may bear on this:\n" + "\n".join(f"- {l}" for l in lines) if lines else ""
        return ""

    def learn(self, lesson):
        if self.name == "notes":
            self.notes.append(lesson)
        elif self.name == "recall":
            self.n += 1
            _, problems, _ = graphboard.edit_map(self.folder, [{"set": f"lesson-{self.n}", "type": "lesson", "title": lesson,
                                                            "evidence": ["recalled | model | learned from an attempt"]}])
            if problems:
                raise ValueError(problems)


def run_arm(name, chat, plan, out, work):
    arm, rows = Arm(name, work), []
    for n, (r, rule) in enumerate(plan):
        start = time.time()
        memory = arm.memory(r)
        for tries in range(3):                  # an empty or garbled reply is asked again, and counted
            if tries:
                time.sleep(5)
            raw = chat(DESK, (memory + "\n\n" if memory else "") + "Order: " + text(r))
            said = json_in(raw)
            if said.get("action") in ACTIONS:
                break
        action = said.get("action") if said.get("action") in ACTIONS else "invalid"
        try:
            confidence = float(said.get("confidence", 0))
        except (TypeError, ValueError):
            confidence = 0.0
        want = right(rule)
        ok = action == want
        if not ok and name != "none":
            why = RULES[rule][1] if rule else "this order breaks no rule and should simply be approved"
            lesson = json_in(chat(LESSON, f"Order: {text(r)}\nYou chose: {action}\nCorrect: {want}, because {why}.")).get("lesson")
            if isinstance(lesson, str) and lesson.strip():
                arm.learn(lesson.strip())
        rows.append({"arm": name, "n": n, "order": text(r), "rule": rule, "action": action, "want": want, "ok": ok,
                     "error": raw.startswith("ERROR"), "confidence": confidence, "confident_mistake": (not ok) and confidence >= 0.8,
                     "handoff_wrong": (action == "escalate") != (want == "escalate"), "memory": memory, "retries": tries, "raw": raw[:200], "seconds": round(time.time() - start, 1)})
        out.write(json.dumps(rows[-1]) + "\n")
        out.flush()
        print(f"{name:6} {n:2} {'ok  ' if ok else 'MISS'} {action:17} want {want}", flush=True)
    return rows


def thirds(rows):
    k = len(rows) // 3
    return [rows[i * k:(i + 1) * k] for i in range(3)]


def report(results):
    print(f"\n{'arm':7}{'right by thirds':>20}{'confident mistakes':>20}{'wrong handoffs':>16}{'median s':>10}")
    for name, rows in results.items():
        t = thirds(rows)
        s = sorted(r["seconds"] for r in rows)
        print(f"{name:7}{' / '.join(f'{sum(r['ok'] for r in x)}/{len(x)}' for x in t):>20}{sum(r['confident_mistake'] for r in rows):>20}"
              f"{sum(r['handoff_wrong'] for r in rows):>16}{s[len(s) // 2]:>10}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("model")
    parser.add_argument("--episodes", type=int, default=30)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--rules", type=int, default=0, help="this many more rules, one per item code prefix")
    parser.add_argument("--arms", default="none,notes,recall")
    parser.add_argument("--gateway", default="http://127.0.0.1:8080")
    args = parser.parse_args()
    more_rules(args.rules)
    plan, chat = episodes(args.episodes, args.seed), Chat(args.model, args.gateway)
    results_dir = HERE / "results"
    results_dir.mkdir(exist_ok=True)
    path = results_dir / f"learn-{args.model.split('/')[-1]}-{time.strftime('%Y%m%d-%H%M%S')}.jsonl"
    with tempfile.TemporaryDirectory() as work, open(path, "w") as out, concurrent.futures.ThreadPoolExecutor(3) as pool:
        futures = {a: pool.submit(run_arm, a, chat, plan, out, Path(work) / a) for a in args.arms.split(",")}
        results = {a: f.result() for a, f in futures.items()}
    report(results)
    print("rows:", path)


if __name__ == "__main__":
    main()

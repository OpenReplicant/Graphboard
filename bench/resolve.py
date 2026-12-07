#!/usr/bin/env -S uv run --script
# /// script
# requires-python = "==3.12.*"
# dependencies = ["pyyaml"]
# ///
"""Same thing or new? Compares ways of deciding it on the labelled pairs in pairs.yaml.

    bench/resolve.py [--embed MODEL ...] [--decider URL]

Rules go first in every arm. Where they are not sure, the arm's score decides: at or above the upper line it merges,
at or below the lower line it makes a new item, in between it leaves it to the user. Both lines are set on one half of
the pairs, as far out as needed to make no mistake there, and everything reported is from the other half.
Embeddings come from LM Studio, the decision model from a local /v1/systemone server. Model answers are kept in
results/, so a second run asks nothing.
"""

import argparse
import json
import math
import re
import time
import unicodedata
import urllib.request
from difflib import SequenceMatcher
from pathlib import Path

import yaml

HERE = Path(__file__).parent
CACHE = HERE / "results" / "resolve-cache.json"
LABELS = ("same", "different", "unclear")


def load():
    rows = []
    for group, entries in yaml.safe_load((HERE / "pairs.yaml").read_text())["groups"].items():
        for n, (label, title, type_, knows, mention, said) in enumerate(entries):
            assert label in LABELS, label
            rows.append({"group": group, "half": "set" if n % 2 == 0 else "score", "label": label, "title": title,
                         "type": type_, "knows": knows, "mention": mention, "said": said})
    return rows


# --- rules. Telling numbers and codes apart follows er/text.py in the owner's entity-resolution demo.

def words(text):
    text = unicodedata.normalize("NFKD", text)
    text = "".join(c for c in text if not unicodedata.combining(c)).lower()
    found = [w for w in re.split(r"[^0-9a-z.]+", text) if w.strip(".")]
    return [w.strip(".") for w in found if w.strip(".") not in ("the", "a", "an", "my", "our")]


def aliases(row):
    return re.findall(r"(?:also called|nicknamed|answers to) ([A-Z][\w]*(?: [A-Z]\w*)*|\w+)", row["knows"])


def numbers(ws):
    return {w for w in ws if any(c.isdigit() for c in w)}


def rules(row):
    """(verdict or None, score for the rules arm's unsure pairs)."""
    said, held = words(row["mention"]), words(row["title"])
    names = ["".join(held), *("".join(words(a)) for a in aliases(row))]
    if "".join(said) in names:
        return "same", 1.0
    if numbers(said) and numbers(held) and not numbers(said) & numbers(held):
        return "different", 0.0
    a, b = set(said), set(held)
    overlap = len(a & b) / min(len(a), len(b)) if a and b else 0.0
    letters = SequenceMatcher(None, " ".join(said), " ".join(held)).ratio()
    if a - b and b - a:  # each has a word the other lacks: variants more often than one thing
        overlap *= 0.5
    return None, (overlap + letters) / 2


# --- models

def cache():
    return json.loads(CACHE.read_text()) if CACHE.exists() else {}


def post(url, body):
    request = urllib.request.Request(url, json.dumps(body).encode(),
                                     {"content-type": "application/json", "user-agent": "graphboard-bench"})
    with urllib.request.urlopen(request, timeout=300) as reply:
        return json.load(reply)


def embeddings(rows, model, url, kept):
    stored = [f"{r['title']}, a {r['type']}: {r['knows']}" for r in rows]
    used = [f"{r['mention']}: {r['said']}" for r in rows]
    want = [t for t in stored + used if f"embed|{model}|{t}" not in kept]
    if want:
        reply = post(url + "/v1/embeddings", {"model": model, "input": want})
        for text, item in zip(want, sorted(reply["data"], key=lambda d: d["index"])):
            kept[f"embed|{model}|{text}"] = item["embedding"]

    def cosine(a, b):
        return sum(x * y for x, y in zip(a, b)) / math.sqrt(sum(x * x for x in a) * sum(y * y for y in b))

    return [cosine(kept[f"embed|{model}|{a}"], kept[f"embed|{model}|{b}"]) for a, b in zip(stored, used)]


WORDINGS = {
    "refer": "Do the words in `words`, as used in `message`, refer to the stored thing itself? Answer no if they "
             "mean something else: another thing with a similar name, a part or belonging of it, or a different one "
             "of the same kind.",
    "duplicate": "A memory holds `stored`. Should what `words` means in `message` be recorded on that same entry, "
                 "rather than as a new entry?",
}


def decisions(rows, wording, url, kept):
    scores, seconds = [], []
    for r in rows:
        state = {"stored": {"name": r["title"], "type": r["type"], "known": r["knows"]},
                 "message": r["said"], "words": r["mention"]}
        key = f"decide|{wording}|{json.dumps(state, sort_keys=True)}"
        if key not in kept:
            start = time.time()
            reply = post(url + "/v1/systemone", {"model": "local", "state": state, "questions": {
                "same": {"type": "noul", "instructions": WORDINGS[wording]}}})
            kept[key] = {"answer": reply["answers"]["same"], "seconds": time.time() - start}
        scores.append(float(kept[key]["answer"]["noul"]))
        seconds.append(kept[key]["seconds"])
    return scores, sorted(seconds)[len(seconds) // 2]


# --- judging

def lines(rows, scores, settled):
    """The upper and lower lines: no wrong merge and no wrong split among the unsettled pairs of the setting half."""
    mine = [(s, r["label"]) for r, s, v in zip(rows, scores, settled) if r["half"] == "set" and v is None]
    high = max((s for s, label in mine if label != "same"), default=-math.inf)
    low = min((s for s, label in mine if label != "different"), default=math.inf)
    return high, low  # merge strictly above `high`, new strictly below `low`


def verdicts(scores, settled, high, low):
    out = []
    for score, verdict in zip(scores, settled):
        if verdict is None:
            merge, new = score > high, score < low
            verdict = "same" if merge and not new else "different" if new and not merge else "ask"
        out.append(verdict)
    return out


def tally(rows, out, half="score"):
    t = dict.fromkeys(("right", "wrong merge", "wrong split", "asked, needed", "asked, avoidable"), 0)
    for r, v in zip(rows, out):
        if r["half"] != half:
            continue
        if v == "ask":
            t["asked, needed" if r["label"] == "unclear" else "asked, avoidable"] += 1
        elif v == r["label"]:
            t["right"] += 1
        else:
            t["wrong merge" if v == "same" else "wrong split"] += 1
    return t


def calibration(rows, scores):
    """How far a probability is from the share of pairs that really are the same (clear pairs only)."""
    pairs = [(s, r["label"] == "same") for r, s in zip(rows, scores) if r["label"] != "unclear"]
    bins = {}
    for s, y in pairs:
        bins.setdefault(min(int(s * 5), 4), []).append((s, y))
    ece = sum(abs(sum(s for s, _ in b) - sum(y for _, y in b)) for b in bins.values()) / len(pairs)
    table = [(f"{k / 5:.1f}-{(k + 1) / 5:.1f}", len(b), sum(y for _, y in b) / len(b)) for k, b in sorted(bins.items())]
    return ece, table


def show(name, rows, out, detail):
    t = tally(rows, out)
    print(f"{name:<34}" + "".join(f"{v:>18}" for v in t.values()))
    if detail:
        for r, v in zip(rows, out):
            if r["half"] == "score" and v != "ask" and v != r["label"]:
                print(f"      {r['group']}: \"{r['mention']}\" vs {r['title']} -> {v} (is {r['label']})")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--embed", nargs="*", default=[], help="LM Studio embedding model names")
    parser.add_argument("--lmstudio", default="http://127.0.0.1:1234")
    parser.add_argument("--decider", help="base URL of a /v1/systemone server")
    parser.add_argument("--detail", action="store_true", help="list the mistakes")
    args = parser.parse_args()
    rows, kept = load(), cache()
    ruled = [rules(r) for r in rows]
    settled, plain = [v for v, _ in ruled], [s for _, s in ruled]
    scored = [r for r in rows if r["half"] == "score"]
    print(f"{len(rows)} pairs; lines set on {len(rows) - len(scored)}, scored on {len(scored)} "
          f"({sum(r['label'] == 'unclear' for r in scored)} of them rightly left to the user)")
    columns = ("right", "wrong merge", "wrong split", "asked, needed", "asked, avoidable")
    print(f"{'':<34}" + "".join(f"{c:>18}" for c in columns))
    show("rules", rows, verdicts(plain, settled, *lines(rows, plain, settled)), args.detail)
    # Added after the first run, where every wrong merge came from trusting an identical name.
    wary = [None if v == "same" else v for v in settled]
    arms = {}
    for model in args.embed:
        arms[f"rules + {model.removeprefix('text-embedding-')}"] = embeddings(rows, model, args.lmstudio, kept)
    times, raw = {}, {}
    if args.decider:
        for wording in WORDINGS:
            raw[wording], times[wording] = decisions(rows, wording, args.decider, kept)
            arms[f"rules + decider ({wording})"] = raw[wording]
    CACHE.parent.mkdir(exist_ok=True)
    CACHE.write_text(json.dumps(kept))
    for title, fixed in (("an identical name or alias merges", settled), ("an identical name is only scored", wary)):
        print(f"\n{title}")
        for name, scores in {"rules alone": plain, **arms}.items():
            high, low = lines(rows, scores, fixed)
            show(name, rows, verdicts(scores, fixed, high, low), args.detail)
            print(f"      lines: merge above {high:.3f}, new below {low:.3f}")
    nothing = [None] * len(rows)
    for wording, scores in raw.items():
        print(f"\ndecider alone, {wording}: median {times[wording]:.1f} s a question")
        show("  lines set on the other half", rows, verdicts(scores, nothing, *lines(rows, scores, nothing)),
             args.detail)
        for sure in (0.5, 0.9):
            show(f"  taken at its word, {sure} sure", rows,
                 verdicts(scores, nothing, sure - 1e-9, 1 - sure + 1e-9), False)
        ece, table = calibration(rows, scores)
        print(f"  calibration error {ece:.3f}; said / pairs / really same: "
              + ", ".join(f"{b}: {n}, {share:.0%}" for b, n, share in table))
    if len(raw) == 2:
        a, b = raw.values()
        flips = sum((x > 0.5) != (y > 0.5) for x, y in zip(a, b))
        print(f"\nchanging only the wording of the question flips {flips} of {len(a)} answers; "
              f"mean change in probability {sum(abs(x - y) for x, y in zip(a, b)) / len(a):.2f}")


if __name__ == "__main__":
    main()

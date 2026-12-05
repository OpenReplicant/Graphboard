"""Is this a new thing, or one the map already holds? A module, off unless the instance asks for it.

    same: {decider: http://127.0.0.1:8092}      # in ROOT/mapkit.yaml, which only the user writes

Before remember makes a new item, a decision model on this machine is asked about the likeliest existing ones. It
never merges by itself. Surely the same: the model is told to add to that item. Unsure: the new item waits for the
user. Surely different: nothing happens. Every question and answer goes to .mapkit/same.jsonl, to recalibrate from.

The two lines belong to this wording and this model (Decider Flash v1.3 v4-noncausal): bench/resolve.py set them on
half of bench/pairs.yaml, made-up pairs, and saw one wrong "same" on the other half. Change either, set them again."""

import datetime
import json
import re
import urllib.parse
import urllib.request
from difflib import SequenceMatcher
from pathlib import Path

import yaml

SAME, NEW = 0.845, 0.050     # above: the same thing. Below: a new one. Between: ask the user
ASKED = 8                    # existing items put to the model, likeliest first
WORDING_ID = "refer-1"
WORDING = ("Do the words in `words`, as used in `message`, refer to the stored thing itself? Answer no if they "
           "mean something else: another thing with a similar name, a part or belonging of it, or a different one "
           "of the same kind.")


def decider(folder):
    """The decision model's address for the instance FOLDER is in, or None: the module is off."""
    try:
        url = ((yaml.safe_load((Path(folder).resolve().parent / "mapkit.yaml").read_text()) or {}).get("same") or {}).get("decider")
    except FileNotFoundError:
        return None
    except (OSError, yaml.YAMLError, AttributeError) as error:
        raise ValueError(f"mapkit.yaml: {error}")
    if url and urllib.parse.urlsplit(str(url)).hostname not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("mapkit.yaml: same.decider must be on this computer; what the map holds is sent to it")
    return str(url).rstrip("/") if url else None


def words(text):
    return [w for w in re.split(r"[^0-9a-z]+", str(text).lower()) if w and w not in ("the", "a", "an", "my", "our")]


def likeliest(new, existing):
    """The existing items worth asking about: close in letters or words, or of the same type."""
    def score(item):
        a, b = words(new["title"]), words(item["title"])
        numbers = [{w for w in ws if any(c.isdigit() for c in w)} for ws in (a, b)]
        if all(numbers) and not numbers[0] & numbers[1]:
            return 0.0                                      # "router 1" is not "router 2"
        shared = len(set(a) & set(b)) / max(1, min(len(a), len(b)))
        close = (shared + SequenceMatcher(None, " ".join(a), " ".join(b)).ratio()) / 2
        return close + (1 if item["type"] == new["type"] else 0) if close > 0.3 or item["type"] == new["type"] else 0.0
    ranked = sorted(((score(i), i) for i in existing), key=lambda p: -p[0])
    return [i for s, i in ranked if s > 0][:ASKED]


def ask(url, state):
    """(probability that they are the same, the model's name) from a /v1/systemone server."""
    body = {"model": "local", "state": state, "questions": {"same": {"type": "noul", "instructions": WORDING}}}
    request = urllib.request.Request(url + "/v1/systemone", json.dumps(body).encode(), {"content-type": "application/json"})
    with urllib.request.urlopen(request, timeout=30) as reply:
        answer = json.load(reply)
    return float(answer["answers"]["same"]["noul"]), str(answer.get("model") or "")


def record(folder):
    return Path(folder) / ".mapkit" / "same.jsonl"


def told_before(folder, name):
    try:
        lines = record(folder).read_text().splitlines()
    except FileNotFoundError:
        return False
    return any(r.get("new") == name and r.get("verdict") == "same" for r in map(json.loads, lines))


def check(folder, new, existing, message):
    """NEW: {name, type, title}; EXISTING: [{name, type, title, known}]; MESSAGE: the words it came from.
    Returns None if the module is off, else {verdict: same | ask | new | unchecked, item, p, again}."""
    url = decider(folder)
    if not url:
        return None
    again, best, model = told_before(folder, new["name"]), None, ""
    try:
        for item in likeliest(new, existing):
            state = {"stored": {"name": item["title"], "type": item["type"], "known": item["known"]},
                     "message": message, "words": new["title"]}
            p, model = ask(url, state)
            if best is None or p > best[0]:
                best = (p, item, state)
    except (OSError, ValueError, KeyError, TypeError) as error:
        return {"verdict": "unchecked", "item": None, "p": None, "again": again, "why": str(error)[:100]}
    if best is None:
        return {"verdict": "new", "item": None, "p": None, "again": again}
    p, item, state = best
    verdict = "same" if p > SAME else "new" if p < NEW else "ask"
    record(folder).parent.mkdir(parents=True, exist_ok=True)
    with open(record(folder), "a") as f:
        f.write(json.dumps({"at": datetime.datetime.now().isoformat(timespec="seconds"), "wording": WORDING_ID,
                            "model": model, "state": state, "p": p, "lines": [SAME, NEW], "verdict": verdict,
                            "new": new["name"], "item": item["name"]}, ensure_ascii=False) + "\n")
    return {"verdict": verdict, "item": item["name"], "p": p, "again": again}

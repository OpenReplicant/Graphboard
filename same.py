"""Is this a new thing, or one the board already holds? A module, off unless the instance asks for it.

    same: {decider: http://127.0.0.1:8092}      # in ROOT/graphboard.yaml, which only the user writes

Before remember makes a new item, a decision model on this machine is asked about the likeliest existing ones. It
never merges by itself. Surely the same: the model is told to add to that item. Unsure: the new item waits for the
user. Surely different: nothing happens. Every question and answer goes to .graphboard/same.jsonl, and so does what the
user then says about a held item: approving it as new says different, "it is X" says same, rejecting it says neither.

The two shipped lines belong to this wording and Decider Flash v1.3 v4-noncausal: bench/resolve.py set them on half
of bench/pairs.yaml, made-up pairs, and saw one wrong "same" on the other half. `graphboard.py calibrate ROOT` shows what
the user's answers support (calibrate.py) and, run by the user with --apply, writes ROOT/same-lines.yaml for the
model that gave them. Change WORDING, change WORDING_ID."""

import json
import re
import sys
import urllib.parse
import urllib.request
from difflib import SequenceMatcher
from pathlib import Path

import yaml

import calibrate

KIND = "same-or-new"
SAME, NEW = 0.845, 0.050     # shipped lines. Above: the same thing. Below: a new one. Between: ask the user
ASKED = 8                    # existing items put to the model, likeliest first
WORDING_ID = "refer-1"
WORDING = ("Do the words in `words`, as used in `message`, refer to the stored thing itself? Answer no if they "
           "mean something else: another thing with a similar name, a part or belonging of it, or a different one "
           "of the same kind.")


def decider(folder):
    """The decision model's address for the instance FOLDER is in, or None: the module is off."""
    try:
        url = ((yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}).get("same") or {}).get("decider")
    except FileNotFoundError:
        return None
    except (OSError, yaml.YAMLError, AttributeError) as error:
        raise ValueError(f"graphboard.yaml: {error}")
    if url and urllib.parse.urlsplit(str(url)).hostname not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("graphboard.yaml: same.decider must be on this computer; what the board holds is sent to it")
    return str(url).rstrip("/") if url else None


def words(text):
    return [w for w in re.split(r"[^0-9a-z]+", str(text).lower()) if w and w not in ("the", "a", "an", "my", "our")]


def likeliest(new, existing):
    """The existing items worth asking about: close in letters or words, or of the same type."""
    def score(item):                                     # by whichever of its names is likeliest
        return max(score_as(item, title) for title in (item["title"], *item.get("aliases", ())))

    def score_as(item, title):
        a, b = words(new["title"]), words(title)
        numbers = [{w for w in ws if any(c.isdigit() for c in w)} for ws in (a, b)]
        if all(numbers) and not numbers[0] & numbers[1]:
            return 0.0                                      # "router 1" is not "router 2"
        shared = len(set(a) & set(b)) / max(1, min(len(a), len(b)))
        close = (shared + SequenceMatcher(None, " ".join(a), " ".join(b)).ratio()) / 2
        return close + (1 if item["type"] == new["type"] else 0) if close > 0.3 or item["type"] == new["type"] else 0.0
    ranked = sorted(((score(i), i) for i in existing), key=lambda p: -p[0])
    return [i for s, i in ranked if s > 0][:ASKED]


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def ask(url, state):
    """(probability that they are the same, the model's name) from a /v1/systemone server."""
    body = {"model": "local", "state": state, "questions": {"same": {"type": "noul", "instructions": WORDING}}}
    request = urllib.request.Request(url + "/v1/systemone", json.dumps(body).encode(), {"content-type": "application/json"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), Stay)
    with opener.open(request, timeout=30) as reply:
        answer = json.load(reply)
    return float(answer["answers"]["same"]["noul"]), str(answer.get("model") or "")


def record(folder):
    return Path(folder) / ".graphboard" / "same.jsonl"


def applied(root):
    return Path(root) / "same-lines.yaml"


def told_before(folder, name):
    return any(r.get("new") == name and r["verdict"] == "yes" for r in calibrate.read(record(folder)))


def check(folder, new, existing, message):
    """NEW: {name, type, title}; EXISTING: [{name, type, title, known}]; MESSAGE: the words it came from.
    Returns None if the module is off, else {verdict: same | ask | new | unchecked, item, p, again, id}."""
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
    above, below = calibrate.lines_for(applied(Path(folder).resolve().parent), KIND, WORDING_ID, model, SAME, NEW)
    verdict = "same" if p > above else "new" if p < below else "ask"
    made = calibrate.decided(record(folder), KIND, WORDING_ID, model, state, p, above, below,
                             {"same": "yes", "new": "no", "ask": "ask"}[verdict], new=new["name"], item=item["name"])
    return {"verdict": verdict, "item": item["name"], "p": p, "again": again, "id": made}


def label(folder, held, value, basis, who, bulk=False, save=None):
    """The user acted on a held item. HELD: its queue entry's "same"; VALUE: True same, False different, None unsaid."""
    calibrate.labelled(record(folder), held["id"], value, basis, who, bulk, save)


def retract(folder, save):
    calibrate.retracted(record(folder), save)


# --- what the user's answers support

def gathered(root):
    """{model: records} for the current wording, over every board under ROOT; and how many records are of other wordings."""
    found, other = {}, 0
    for path in sorted(Path(root).glob("*/.graphboard/same.jsonl")):
        for r in calibrate.read(path):
            if r["kind"] == KIND and r["wording"] == WORDING_ID:
                found.setdefault(r["model"], []).append(r)
            else:
                other += 1
    return found, other


def report(root, target):
    """(text, {(wording, model): fit}) for the instance at ROOT."""
    found, other = gathered(root)
    out, fits = [f"{KIND}, wording {WORDING_ID}, target: error under {target:.0%} (Wilson 95%), which takes "
                 f"{calibrate.needed(target)} cases beyond a line without one error"], {}
    for model, records in sorted(found.items()):
        f = fits[(WORDING_ID, model)] = calibrate.fit(records, SAME, NEW, target)
        above, below = calibrate.lines_for(applied(root), KIND, WORDING_ID, model, SAME, NEW)
        answered, silent = calibrate.evidence(records)
        out += [f'\nmodel "{model}": {len(records)} asked; {f["answered"]} answered ({f["yes_answers"]} the same, '
                f'{f["answered"] - f["yes_answers"]} different); {f["unanswered"]} rejected without saying which']
        for side, name, in_use, shipped, points in (
                ("yes", "same above", above, SAME, [(p, v) for p, v in answered if p > above]),
                ("no", "new below", below, NEW, [(p, not v) for p, v in answered if p < below] + [(p, False) for p in silent if p < below])):
            have, would = calibrate.bound(points), f[side]
            out += [f'  "{name} {in_use:.3f}" in use ({"shipped" if in_use == shipped else "applied"}): '
                    + (f'{have["accepted"]} cases beyond it, {have["errors"]} wrong: error under {have["upper"]:.1%}'
                       if have["accepted"] else "no cases beyond it, so nothing can be claimed")]
            if would["claim"]:
                why = "set from answers: {accepted} cases beyond it, {errors} wrong, error under {upper:.1%}".format(**would["claim"])
            else:
                why = "the shipped line: too few good answers to set one"
            out += [f'      applying would give "{name} {would["line"]:.3f}", {why}']
        if not model:
            out += ["  the server gave no model name, so nothing can be applied to it"]
    if not found:
        out += [f"\nnothing asked yet under {root}: the shipped lines apply (same above {SAME}, new below {NEW})"]
    if other:
        out += [f"\n{other} records of another wording or kind are not counted"]
    out += ["\nThe shipped lines were set on made-up pairs, for Decider Flash v1.3 v4-noncausal.",
            "Only held items are answered. Under the \"new\" line things save without asking, so answers cannot show that "
            "line to be too high. Over the \"same\" line only what the model sent again is held, which overstates its errors.",
            'A rejection without "it is X" counts against "new".']
    return "\n".join(out), fits


def command(root, apply=False, target=calibrate.TARGET, records=False):
    """graphboard.py calibrate ROOT: show; --records: the records, one JSON line each; --apply: the user, at a terminal."""
    root = Path(root).expanduser().resolve()
    if not 0 < target < 1:
        raise ValueError("the target is a share between 0 and 1, such as 0.05")
    if records:
        return "\n".join(json.dumps(r, ensure_ascii=False) for rs in gathered(root)[0].values() for r in rs)
    if apply and not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise ValueError("applying lines is the user's act: run this yourself in a terminal")
    text, fits = report(root, target)
    if not apply:
        return text
    print(text)
    if input("\nType apply to use these lines: ").strip() != "apply":
        return "nothing changed"
    written = calibrate.keep_lines(applied(root), KIND, fits)
    return (f"applied for {', '.join(e['model'] for e in written)}: {applied(root)}" if written
            else "the shipped lines stay: nothing else is supported")

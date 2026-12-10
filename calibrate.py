"""A record of a decision model's yes/no answers and the user's, and lines set from them.

The record, shared in shape with anything else that asks a decision model (read() returns it):

    {format: "decision/1", id, kind, wording, model, state, p,      p: the model's probability of yes
     thresholds: {yes_above, no_below}, verdict: yes|no|ask, when,  what was done with it then
     label: null | {value: true|false|null, basis, who, when, bulk}}

value null: the user acted on it without saying what the answer was. On disk it is append-only JSON lines: the
decision, then {format, record: "label", of: id, ...}, and {format, record: "retract", save} when an answer is undone.

Lines belong to one kind, wording and model. The method is Cascode's (cascode/calibration/fit.py, imported): an isotonic
curve, then the widest region whose Wilson 95% upper bound on the error is within the target, never reaching where the
curve says the other answer is as likely. With no errors at all that takes 73 answers for a target of 5%."""

import datetime
import json
import math
import uuid
from pathlib import Path

import yaml



def _fit():
    """Cascode's fitting module, imported when a line is first fitted, so graphboard runs without Cascode."""
    try:
        from cascode.calibration import fit
    except ImportError as e:
        raise ImportError("calibration needs Cascode (cascode.calibration.fit): put the Cascode folder on PYTHONPATH "
                          "(for example ../Dual-Process Harness, or CASCODE=<folder> with ./test.sh); "
                          f"nothing else in graphboard needs it ({e})") from e
    return fit


def wilson_upper(*args, **kwargs):
    return _fit().wilson_upper(*args, **kwargs)


def widest(*args, **kwargs):
    return _fit().widest(*args, **kwargs)

FORMAT = "decision/1"
TARGET = 0.05
Z = 1.959964


# --- the method

def needed(target=TARGET):
    """How many answers without one error it takes to claim an error within TARGET."""
    n = 1
    while wilson_upper(0, n) > target:
        n += 1
    return n


def bound(points):
    """What can be said of POINTS, [(score, right)], all accepted: {accepted, errors, upper}."""
    errors = sum(not right for _, right in points)
    return {"accepted": len(points), "errors": errors, "upper": wilson_upper(errors, len(points))}


# --- the record

def now():
    return datetime.datetime.now().isoformat(timespec="seconds")


def append(path, entry):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a") as f:
        f.write(json.dumps({"format": FORMAT, **entry}, ensure_ascii=False) + "\n")


def decided(path, kind, wording, model, state, p, yes_above, no_below, verdict, **extra):
    """Log one answer of a decision model. Returns its id."""
    made = uuid.uuid4().hex[:12]
    append(path, {"record": "decision", "id": made, "kind": kind, "wording": wording, "model": model, "state": state,
                  "p": p, "thresholds": {"yes_above": yes_above, "no_below": no_below}, "verdict": verdict,
                  "when": now(), **extra})
    return made


def labelled(path, of, value, basis, who, bulk=False, save=None):
    """Log what the user's act said about decision OF. SAVE names the saved board, so that undoing it takes this back."""
    append(path, {"record": "label", "of": of, "value": value, "basis": basis, "who": who, "when": now(), "bulk": bulk,
                  **({"save": save} if save else {})})


def retracted(path, save):
    if Path(path).is_file():
        append(path, {"record": "retract", "save": save, "when": now()})


def read(path):
    """The records in PATH, oldest first, each with its label."""
    try:
        lines = Path(path).read_text().splitlines()
    except FileNotFoundError:
        return []
    made, labels = {}, []
    for e in (json.loads(line) for line in lines if line.strip()):
        if e.get("format") != FORMAT:
            continue                                         # logged before records had ids: nothing can answer them
        if e["record"] == "decision":
            made[e["id"]] = {**{k: v for k, v in e.items() if k != "record"}, "label": None}
        elif e["record"] == "label":
            labels.append(e)
        elif e["record"] == "retract":
            labels = [l for l in labels if l.get("save") != e["save"]]
    for l in labels:
        if l["of"] in made:
            made[l["of"]]["label"] = {k: l[k] for k in ("value", "basis", "who", "when", "bulk")}
    return list(made.values())


# --- lines from the record

def evidence(records):
    """(answered {p, value}, p of those acted on without an answer), one for each distinct question: asking the same
    thing twice is not two answers. An answer given to several at once is not counted as one."""
    answered, silent = {}, {}
    for r in records:
        key, label = json.dumps(r["state"], sort_keys=True), r["label"]
        if not label:
            continue
        if label["value"] is None:
            silent[key] = r["p"]
        elif not label["bulk"]:
            answered[key] = (r["p"], bool(label["value"]))
    return list(answered.values()), [p for k, p in silent.items() if k not in answered]


def fit(records, yes_above, no_below, target=TARGET):
    """The lines for RECORDS (one kind, wording and model), starting from the shipped ones. For each side the line the
    answers set; a side they cannot set keeps the shipped line.

    Rejecting without answering is the natural reply to a duplicate, so on the "no" side each such case counts as an
    error. On the "yes" side the same gap hides yeses, which only makes that side look worse than it is. Answers come
    from some cases and not others (the caller knows which), so a claim is about the answered ones; carrying it to
    the rest assumes the share of yeses never falls as p rises."""
    answered, silent = evidence(records)
    sides = {"yes": ([(p, v) for p, v in answered], yes_above),
             "no": ([(-p, not v) for p, v in answered] + [(-p, False) for p in silent], -no_below)}
    out = {"answered": len(answered), "yes_answers": sum(v for _, v in answered), "unanswered": len(silent),
           "target": target}
    for side, (points, shipped) in sides.items():
        sign = 1 if side == "yes" else -1
        found = widest(points, target)
        # the comparisons are strict, so the line goes a hair outside the last accepted answer
        line = sign * (math.nextafter(found["at"], -math.inf) if found else shipped)
        out[side] = {"line": line, "from": "answers" if found else "shipped", "claim": found}
    out["no"]["line"] = min(out["no"]["line"], out["yes"]["line"])      # they never overlap
    return out


# --- lines in use

def entries(path):
    try:
        return list((yaml.safe_load(Path(path).read_text()) or {}).get("lines") or [])
    except FileNotFoundError:
        return []
    except (OSError, yaml.YAMLError, AttributeError, TypeError) as error:
        raise ValueError(f"{Path(path).name}: {error}")


def lines_for(path, kind, wording, model, yes_above, no_below):
    """(yes_above, no_below): the applied lines for exactly this kind, wording and model, else the ones passed in."""
    for e in entries(path):
        if model and (e.get("kind"), e.get("wording"), e.get("model")) == (kind, wording, model):
            try:
                return float(e["yes_above"]), float(e["no_below"])
            except (KeyError, TypeError, ValueError) as error:
                raise ValueError(f"{Path(path).name}: {error}")
    return yes_above, no_below


def keep_lines(path, kind, fits):
    """Replace the applied lines of KIND by those in FITS, {(wording, model): fit()}. Returns the entries written."""
    mine = [{"kind": kind, "wording": w, "model": m, "yes_above": f["yes"]["line"], "no_below": f["no"]["line"],
             "target": f["target"], "applied": now(), "basis": {s: {"from": f[s]["from"], **(f[s]["claim"] or {})}
                                                              for s in ("yes", "no")}}
            for (w, m), f in fits.items() if m and any(f[s]["from"] != "shipped" for s in ("yes", "no"))]
    kept = [e for e in entries(path) if e.get("kind") != kind]
    Path(path).write_text("# Lines set from your answers. Applying them is your act; delete this file to go back to the "
                          "shipped ones.\n" + yaml.safe_dump({"lines": kept + mine}, sort_keys=False, allow_unicode=True))
    return mine

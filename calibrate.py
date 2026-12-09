"""A record of a decision model's yes/no answers and the user's, and lines set from them.

The record, shared in shape with anything else that asks a decision model (read() returns it):

    {format: "decision/1", id, kind, wording, model, state, p,      p: the model's probability of yes
     thresholds: {yes_above, no_below}, verdict: yes|no|ask, when,  what was done with it then
     label: null | {value: true|false|null, basis, who, when, bulk}}

value null: the user acted on it without saying what the answer was. On disk it is append-only JSON lines: the
decision, then {format, record: "label", of: id, ...}, and {format, record: "retract", save} when an answer is undone.

Lines belong to one kind, wording and model. The method is the one in the owner's Dual-Process Harness
(cascode/calibration/fit.py), copied: an isotonic curve, then the widest region whose Wilson 95% upper bound on the
error is within the target. With no errors at all that takes 73 answers for a target of 5%. One thing is added: the
region never reaches where the curve says the other answer is as likely, however many easy cases lie beyond."""

import bisect
import datetime
import json
import math
import uuid
from pathlib import Path

import yaml

FORMAT = "decision/1"
TARGET = 0.05
Z = 1.959964


# --- the method

def isotonic(xs, ys):
    """Non-decreasing least-squares fit of YS on XS: a function, linear between its knots and flat outside."""
    blocks = []                                             # [sum_y, n, x_lo, x_hi]
    for x, y in sorted(zip(xs, ys)):
        if blocks and blocks[-1][3] == x:                   # ties share one value
            blocks[-1][0] += y
            blocks[-1][1] += 1
        else:
            blocks.append([y, 1, x, x])
        while len(blocks) > 1 and blocks[-2][0] / blocks[-2][1] > blocks[-1][0] / blocks[-1][1]:
            s, n, _, hi = blocks.pop()
            blocks[-1][0] += s
            blocks[-1][1] += n
            blocks[-1][3] = hi
    knots = [(x, s / n) for s, n, lo, hi in blocks for x in ((lo,) if lo == hi else (lo, hi))]

    def curve(x):
        at = [k[0] for k in knots]
        if x <= at[0]:
            return knots[0][1]
        if x >= at[-1]:
            return knots[-1][1]
        i = bisect.bisect_right(at, x)
        (x0, y0), (x1, y1) = knots[i - 1], knots[i]
        return y0 if x1 == x0 else y0 + (y1 - y0) * (x - x0) / (x1 - x0)
    return curve


def wilson_upper(errors, n, z=Z):
    if n == 0:
        return 1.0
    p = errors / n
    den = 1 + z * z / n
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return min(1.0, (p + z * z / (2 * n) + half) / den)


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


def widest(points, target=TARGET):
    """The lowest score from which up POINTS can be accepted within TARGET, with its bound(); None if there is none."""
    if not points:
        return None
    curve = isotonic([s for s, _ in points], [float(r) for _, r in points])
    fitted = [(curve(s), s, r) for s, r in points]
    for cut in sorted({f for f, _, _ in fitted if f > 0.5}):
        taken = [(s, r) for f, s, r in fitted if f >= cut]
        found = bound(taken)
        if found["upper"] <= target:
            return {"at": min(s for s, _ in taken), **found}
    return None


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

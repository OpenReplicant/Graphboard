"""The window: what one agent sees of a board now, under a budget (docs/boards-design-2026-12-11.md, section 5.3).

    window(folder, agent="agent", message="", budget=None, record=True) -> {text, claims, budget, fields, candidates,
                                                                            actions, see, based_on}
    rank(folder, message, claims=40, data=None, agent="agent") -> [item ids]     the ranked part alone (the benchmark's)

1. Always in: open goals, this agent's tasks that are not done (takenBy), pinned items. Items whose expires date is
   past never show.
2. Ranked in, until the budget is spent: recall.py's score for the message, times salience (window state, default 1);
   ties go to the newer item (its date, at, when, updated or created field), then to the id.
3. Mounted boards (window.mounts: sibling board folders) add their ranked items by reference, board:item, never copied.
4. Rendered as text; a claim not from a trusted source is quoted data under its source.

Settings, `window:` in the board's client.yaml, else in graphboard.yaml beside the board folders:

    budget:  {claims: 40, tokens: 8000}     tokens estimated as characters / 4
    trusted: []                             more sources (a sources: alias, a file prefix, a name) to render as plain
                                            text; the board's own files and the person's stated words always are
    mounts:  []                             sibling board folders whose items enter by reference

Window state, per agent, in .graphboard/windows/<agent>.json: {turn, seen: {id: turn}, salience: {id: 0..1}}.
When record is true, the shown ids and the turn are saved there and a see line goes in the ledger."""

import datetime
import hashlib
import json
import re
from pathlib import Path

import yaml

import graphboard
import ledger
import recall as recalling
import storage

BUDGET = {"claims": 40, "tokens": 8000}
DONE = {"done", "closed", "met", "dropped", "abandoned", "cancelled", "canceled", "finished", "complete", "completed"}
DATES = ("date", "at", "when", "updated", "created")
YES = {"true", "yes", "1"}
SAFE = re.compile(r"[^A-Za-z0-9_.-]")
ACTIONS = {"note": {"params": {"words": "author: s2"}, "risk": "write"},
           "ask": {"params": {"question": "author: s2"}, "risk": "read"}}


# ---- settings and state

def settings(folder):
    folder = Path(folder).resolve()
    found = {}
    for path in (folder.parent / "graphboard.yaml", folder / "client.yaml"):
        try:
            got = (yaml.safe_load(path.read_text()) or {}).get("window")
        except (OSError, yaml.YAMLError, AttributeError):
            got = None
        if isinstance(got, dict):
            found.update(got)
    budget = dict(BUDGET)
    if isinstance(found.get("budget"), dict):
        budget.update({k: int(v) for k, v in found["budget"].items() if k in BUDGET})
    listed = lambda v: [str(x) for x in v] if isinstance(v, list) else ([str(v)] if v else [])
    return {"budget": budget, "trusted": listed(found.get("trusted")), "mounts": listed(found.get("mounts"))}


def state_path(folder, agent):
    return Path(folder).resolve() / ".graphboard" / "windows" / f"{SAFE.sub('_', str(agent))}.json"


def load_state(folder, agent):
    try:
        found = json.loads(state_path(folder, agent).read_text())
    except (OSError, ValueError):
        found = {}
    return {"turn": int(found.get("turn") or 0), "seen": dict(found.get("seen") or {}),
            "salience": dict(found.get("salience") or {})}


def save_state(folder, agent, state):
    path = state_path(folder, agent)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=1, sort_keys=True))
    tmp.replace(path)


# ---- reading items

def raw_items(folder):
    """{id: the item as written}, for what build() flattens (disputed fields, params)."""
    try:
        doc = yaml.safe_load(storage.of(Path(folder)).read() or "") or {}
    except (OSError, yaml.YAMLError, ValueError):
        return {}
    groups = doc.get("items") if isinstance(doc, dict) else None
    return {str(n): {**body, "__type": str(t)} for t, g in (groups or {}).items() if isinstance(g, dict)
            for n, body in g.items() if isinstance(body, dict)}


def field(item, name):
    return str(item["fields"].get(name, "")).strip()


def day(text):
    try:
        return datetime.date.fromisoformat(str(text).strip()[:10])
    except ValueError:
        return None


def expired(item, today):
    when = day(field(item, "expires"))
    return bool(when and when < today)


def dated(item):
    """The item's date as sortable text, or "" when it has none."""
    for name in DATES:
        if (when := day(field(item, name))):
            return when.isoformat()
    return ""


def is_open(item):
    return field(item, "status").lower() not in DONE


def taken_by(item):
    return set(item["rel"].get("takenBy") or []) | {s.strip() for s in field(item, "takenBy").split(",") if s.strip()}


# ---- trust

def trusted(item, folder, config, aliases):
    """Whether ITEM renders as plain text, and the source to name. Inferred or recalled evidence never is; stated
    evidence is when it cites the board's own files, names no file (the person's words), or a source in trusted."""
    if not item["evidence"]:
        return False, "no source"
    for e in item["evidence"]:
        source = e["source"]
        cited = graphboard.CITED.match(source)
        where = cited[1] if cited else source
        if e["trust"] != "stated":
            return False, where
        named = where.split(":", 1)[0] if ":" in where else None
        if any(where == t or where.startswith(t.rstrip("/") + "/") or named == t for t in config["trusted"]):
            continue
        if cited and named is None and named not in aliases:
            path = (Path(folder) / where).resolve()
            if path.is_relative_to(Path(folder).resolve()):
                continue                                           # the board's own file
        if not cited and named is None:
            continue                                               # a person's stated words, no file named
        return False, where
    return True, item["evidence"][0]["source"]


def aliases_of(folder):
    try:
        found = (yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}).get("sources") or {}
    except (OSError, yaml.YAMLError, AttributeError):
        found = {}
    return set(found) if isinstance(found, dict) else set()


# ---- rendering

def quoted(text):
    return '"' + " ".join(str(text).split()).replace('"', "'") + '"'


def disputes(raw):
    """Lines for fields holding several claims: [{value, agent}, ...]."""
    out = []
    for name, value in (raw or {}).items():
        if name != "evidence" and isinstance(value, list) and len(value) > 1 and all(isinstance(v, dict) and "value" in v for v in value):
            out.append(f"  Disputed {name}: " + " vs ".join(f"{v['value']} ({v.get('agent', 'unknown')})" for v in value))
    return out


def line(item, ref, why, trust, source, raw, own):
    title = item["title"] or item["id"]
    if why == "always" and item["type"] == "goal":
        text = f"Goal: {title}" + (" (pinned)" if field(item, "pinned").lower() in YES else "") + f" [{ref}]"
    elif why == "always" and item["type"] == "task" and own:
        text = f"Task {ref}, yours: {title}"
    elif why == "always":
        text = f"Pinned: {ref}, {title}"
    else:
        text = f"Known: {ref}, {title}"
    ev = item["evidence"][0] if item["evidence"] else None
    cite = f" [{ev['trust']} | {ev['source']}]" if ev else ""
    if not trust:
        said = ev["quote"].strip().strip('"') if ev else ""
        text = f"From {source} (untrusted, quoted): {ref}, {quoted(title)}" + (f", {quoted(said)}" if said and said != title else "")
    return "\n".join([text + cite, *disputes(raw)])


def tokens(text):
    return (len(text) + 3) // 4


# ---- ranking

def scored(folder, message, data=None, prefix="", salience=None, said=()):
    """[(sort key, ref, item, board folder)] for every unexpired item that bears on MESSAGE (recall scores it above 0),
    best first. SAID: earlier turns, oldest first, as recall takes them. Small talk brings nothing."""
    folder = Path(folder).resolve()
    data = data or graphboard.build(folder)
    today = datetime.date.today()
    found = recalling.recall(folder, message, list(said), limit=len(data["items"]) + 1, data=data) if str(message).strip() else None
    scores = {e["id"]: e["score"] for e in (found or {}).get("items", [])}
    salience = salience or {}
    out = []
    for item in data["items"]:
        if expired(item, today):
            continue
        if scores.get(item["id"], 0) <= 0:
            continue
        ref = prefix + item["id"]
        weight = float(salience.get(ref, 1))
        out.append(((-scores.get(item["id"], 0) * weight, -weight, _newer(dated(item)), ref), ref, item, folder))
    return sorted(out, key=lambda r: r[0])


def _newer(date):
    """A key that puts later dates first and undated items last."""
    return tuple(-ord(c) for c in date) if date else (1,)


def mounted(folder, config):
    """[(name, folder)] of the mounted boards that exist beside FOLDER."""
    folder = Path(folder).resolve()
    out = []
    for name in config["mounts"]:
        path = (folder.parent / name).resolve()
        if path != folder and path.parent == folder.parent and path.is_dir():
            out.append((path.name, path))
    return out


def ranked(folder, message, data=None, agent="agent", config=None, said=()):
    config = config or settings(folder)
    salience = load_state(folder, agent)["salience"]
    rows = scored(folder, message, data, "", salience, said)
    for name, path in mounted(folder, config):
        rows += scored(path, message, None, f"{name}:", salience, said)
    return sorted(rows, key=lambda r: r[0])


def rank(folder, message, claims=40, data=None, agent="agent", said=()):
    """The ranked part: the best CLAIMS item ids (mounted ones as board:item) for MESSAGE, given the earlier turns
    SAID. Deterministic."""
    return [ref for _, ref, _, _ in ranked(folder, message, data, agent, said=said)[:max(0, int(claims))]]


# ---- the window

def window(folder, agent="agent", message="", budget=None, record=True, said=()):
    folder = Path(folder).resolve()
    config = settings(folder)
    limits = {**config["budget"], **(budget or {})}
    data = graphboard.build(folder)
    today = datetime.date.today()
    raws = {"": raw_items(folder)}
    aliases = {"": aliases_of(folder)}
    claims, lines, used = [], [], 0

    def add(item, ref, why, board_folder, prefix):
        nonlocal used
        if prefix not in raws:
            raws[prefix], aliases[prefix] = raw_items(board_folder), aliases_of(board_folder)
        trust, source = trusted(item, board_folder, config, aliases[prefix])
        own = agent in taken_by(item)
        text = line(item, ref, why, trust, source, raws[prefix].get(item["id"]), own)
        claims.append({"id": ref, "board": board_folder.name, "why": why, "trusted": trust, "line": text})
        lines.append(text)
        used += tokens(text) + 1

    always = []
    for item in data["items"]:
        if expired(item, today):
            continue
        goal = item["type"] == "goal" and is_open(item)
        task = item["type"] == "task" and is_open(item) and agent in taken_by(item)
        if goal or task or field(item, "pinned").lower() in YES:
            always.append((0 if goal else 1 if task else 2, item))
    for _, item in sorted(always, key=lambda p: (p[0], p[1]["id"])):
        add(item, item["id"], "always", folder, "")
    head = [f'Said (quoted): {quoted(message)}'] if str(message).strip() else []
    used += sum(tokens(h) + 1 for h in head)
    footer = "You can: " + " · ".join(
        [f"{n}({', '.join(a['params'])})" for n, a in actions_of(raws[""]).items()])
    used += tokens(footer) + 1
    shown = {c["id"] for c in claims}
    for _, ref, item, board_folder in ranked(folder, message, data, agent, config, said):
        if len(claims) >= limits["claims"]:
            break
        if ref in shown:
            continue
        prefix = "" if board_folder == folder else f"{board_folder.name}:"
        trust, source = trusted(item, board_folder, config, aliases.get(prefix) or aliases_of(board_folder))
        guess = tokens(line(item, ref, "ranked", trust, source, (raws.get(prefix) or {}).get(item["id"]), False)) + 1
        if used + guess > limits["tokens"]:
            break
        add(item, ref, "ranked" if not prefix else "mounted", board_folder, prefix)
        shown.add(ref)
    text = "\n".join([*lines[:sum(c["why"] == "always" for c in claims)], *head,
                      *lines[sum(c["why"] == "always" for c in claims):], footer])
    ids = [c["id"] for c in claims]
    last = ledger.last(folder)
    based_on = last["seq"] if last else None
    state = load_state(folder, agent)
    see = None
    if record:
        state["turn"] += 1
        state["seen"].update({i: state["turn"] for i in ids})
        save_state(folder, agent, state)
        see = ledger.append(folder, "see", agent, "window", ids=ids, based_on=based_on,
                            text_hash="sha256:" + hashlib.sha256(text.encode()).hexdigest())["seq"]
    acts = actions_of(raws[""])
    return {"text": text, "claims": claims,
            "budget": {"claims": limits["claims"], "tokens": limits["tokens"], "used_claims": len(claims),
                       "used_tokens": tokens(text)},
            "fields": {"claims": len(claims), "always": sum(c["why"] == "always" for c in claims),
                       "ranked": sum(c["why"] == "ranked" for c in claims),
                       "mounted": sum(c["why"] == "mounted" for c in claims),
                       "untrusted": sum(not c["trusted"] for c in claims),
                       "goals": [c["id"] for c in claims if c["why"] == "always" and c["line"].startswith("Goal:")],
                       "tasks": [c["id"] for c in claims if c["line"].startswith("Task ")],
                       "turn": state["turn"]},
            "candidates": {f"{n}.{p}": v for n, a in acts.items() for p, v in a["params"].items() if isinstance(v, list)},
            "actions": acts, "see": see, "based_on": based_on}


def actions_of(raw):
    """The two every window offers, and the board's action items: a param with a list of values is finite; any other
    is written by System 2."""
    out = {n: {"params": dict(a["params"]), "risk": a["risk"]} for n, a in ACTIONS.items()}
    for name, body in raw.items():
        if body.get("__type") != "action" or not isinstance(body.get("params"), dict) or name in out:
            continue
        if body.get("risk") not in (None, "read", "write", "destructive"):
            continue
        params = {str(p): [str(x) for x in v] if isinstance(v, list) and v else "author: s2"
                  for p, v in body["params"].items()}
        out[str(name)] = {"params": params, "risk": str(body.get("risk") or "write")}
    return out

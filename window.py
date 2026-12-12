"""The window: what one agent sees of a board now, under a budget (docs/boards-design-2026-12-11.md, section 5.3).

    window(folder, agent="agent", message="", budget=None, record=True) -> {text, claims, budget, fields, candidates,
                                                                            actions, see, based_on}
    rank(folder, message, claims=40, data=None, agent="agent") -> [item ids]     the ranked part alone (the benchmark's)

1. Always in (`always:`, default goals, my tasks, pinned): open goals, this agent's tasks that are not done (takenBy;
   `open tasks` puts every open task in), pinned items. Items whose expires date is past never show.
2. Ranked in, until the budget is spent: recall.py's score for the message, times salience (window state, default 0.5);
   ties go to the newer item (its date, at, when, updated or created field), then to the id.
3. Mounted boards (window.mounts: sibling board folders) add their ranked items by reference, board:item, never copied.
4. Rendered as text; a claim not from a trusted source is quoted data under its source.
An item the agent evicted (evict) is left out of its next recorded window, then comes back.

Settings, `window:` in the board's client.yaml, else in graphboard.yaml beside the board folders; one agent's own under
`keeps: {window: {<agent>: {...}}}` beside them, over the board-wide keys for that agent (instance flat, instance per
agent, board flat, board per agent: the later wins; budget merges key by key):

    budget:  {claims: 40, tokens: 8000}     tokens estimated as characters / 4
    always:  [goals, my tasks, pinned]      also: open tasks (every open task); other words are ignored
    trusted: []                             more sources (a sources: alias, a file prefix, a name) to render as plain
                                            text; the board's own files and the person's stated words always are
    mounts:  []                             sibling board folders whose items enter by reference

Window state, per agent, in .graphboard/windows/<agent>.json: {turn, seen: {id: turn}, salience: {id: 0..1}, evicted}.
When record is true, the shown ids and the turn are saved there and a see line goes in the ledger. seen is the last turn
an item was shown or cited. Salience is set by processors (score_salience; the rule is salience_rule) and changes
nothing on the board: no approval, no ledger line.

Archiving (section 6): archive(folder, id, agent) moves an item to .graphboard/archive/<id>.yaml with an `archive`
ledger line (its changes drop it, so replay follows); restore(folder, id, agent) puts it back with a `restore` line.
An agent may not archive a pinned item or a goal or task it has not taken. retention(folder) applies the board's
keeps.retention rules (evict, archive); there are none unless the board declares them."""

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

NEUTRAL = 0.5                                   # salience nobody has scored
ALWAYS = ("goals", "my tasks", "pinned")

BUDGET = {"claims": 40, "tokens": 8000}
DONE = {"done", "closed", "met", "dropped", "abandoned", "cancelled", "canceled", "finished", "complete", "completed"}
DATES = ("date", "at", "when", "updated", "created")
YES = {"true", "yes", "1"}
SAFE = re.compile(r"[^A-Za-z0-9_.-]")
ACTIONS = {"note": {"description": "Keep these words on the board as a note", "risk": "write",
                    "params": {"words": {"author": "s2"}}},
           "ask": {"description": "Ask the person a question", "risk": "read",
                   "params": {"question": {"author": "s2"}}}}


# ---- settings and state

def settings(folder, agent="agent"):
    folder = Path(folder).resolve()
    found, budget = {}, dict(BUDGET)
    for path in (folder.parent / "graphboard.yaml", folder / "client.yaml"):
        try:
            doc = yaml.safe_load(path.read_text()) or {}
        except (OSError, yaml.YAMLError):
            doc = {}
        doc = doc if isinstance(doc, dict) else {}
        keeps = doc.get("keeps") if isinstance(doc.get("keeps"), dict) else {}
        agents = keeps.get("window") if isinstance(keeps.get("window"), dict) else {}
        for got in (doc.get("window"), agents.get(str(agent))):
            if isinstance(got, dict):
                found.update(got)
                if isinstance(got.get("budget"), dict):
                    budget.update({k: int(v) for k, v in got["budget"].items() if k in BUDGET})
    listed = lambda v: [str(x) for x in v] if isinstance(v, list) else ([str(v)] if v else [])
    return {"budget": budget, "trusted": listed(found.get("trusted")), "mounts": listed(found.get("mounts")),
            "always": always_of(found["always"]) if "always" in found else set(ALWAYS)}


def always_of(said):
    """The kinds an always: list names: goals, my tasks, open tasks, pinned."""
    out = set()
    for word in (said if isinstance(said, list) else [said]):
        word = str(word).lower()
        out |= {"goals"} if "goal" in word else {"pinned"} if "pinned" in word else \
            {"my tasks"} if "my task" in word else {"open tasks"} if "task" in word else set()
    return out


def state_path(folder, agent):
    return Path(folder).resolve() / ".graphboard" / "windows" / f"{SAFE.sub('_', str(agent))}.json"


def load_state(folder, agent):
    try:
        found = json.loads(state_path(folder, agent).read_text())
    except (OSError, ValueError):
        found = {}
    return {"turn": int(found.get("turn") or 0), "seen": dict(found.get("seen") or {}),
            "salience": dict(found.get("salience") or {}), "evicted": list(found.get("evicted") or [])}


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
    elif why == "always" and item["type"] == "task" and field(item, "pinned").lower() not in YES:
        text = f"Task {ref}, open: {title}"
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
        weight = float(salience.get(ref, NEUTRAL))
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
    config = config or settings(folder, agent)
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
    config = settings(folder, agent)
    limits = {**config["budget"], **(budget or {})}
    state = load_state(folder, agent)
    evicted = set(state["evicted"])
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

    always, kinds = [], config["always"]
    for item in data["items"]:
        if expired(item, today) or item["id"] in evicted:
            continue
        goal = "goals" in kinds and item["type"] == "goal" and is_open(item)
        task = item["type"] == "task" and is_open(item) and (
            "open tasks" in kinds or ("my tasks" in kinds and agent in taken_by(item)))
        if goal or task or ("pinned" in kinds and field(item, "pinned").lower() in YES):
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
        if ref in shown or ref in evicted:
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
    see = None
    if record:
        state = load_state(folder, agent)          # read again: a processor may have scored meanwhile
        state["turn"] += 1
        state["seen"].update({i: state["turn"] for i in ids})
        state["evicted"] = []                      # an eviction lasts one turn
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
            "candidates": {f"{n}.{p}": v["choices"] for n, a in acts.items() for p, v in a["params"].items() if "choices" in v},
            "actions": acts, "see": see, "based_on": based_on}


def actions_of(raw):
    """The two every window offers, and the board's action items, in Cascode's action format (cascode/core/actions.py,
    ActionSpace.from_dict): each with a description and a risk; a param with a list of values is a set of choices, any
    other is free text written by System 2 ({"author": "s2"})."""
    out = {n: {"description": a["description"], "params": {p: dict(d) for p, d in a["params"].items()}, "risk": a["risk"]}
           for n, a in ACTIONS.items()}
    for name, body in raw.items():
        if body.get("__type") != "action" or not isinstance(body.get("params"), dict) or name in out:
            continue
        if body.get("risk") not in (None, "read", "write", "destructive"):
            continue
        params = {str(p): {"choices": [str(x) for x in v]} if isinstance(v, list) and v else {"author": "s2"}
                  for p, v in body["params"].items()}
        about = str(body.get("title") or body.get("note") or name)
        out[str(name)] = {"description": about, "params": params, "risk": str(body.get("risk") or "write")}
    return out


# ---- salience (window state: nothing on the board changes, no approval, no ledger line)

RAISE, DECAY, GRACE, FLOOR = 0.1, 0.1, 2, 0.1


def mentioned(row, known):
    """The ids in KNOWN a ledger line's changes name: the item it sets or drops, or a link to it."""
    out = set()
    for c in row.get("changes") or []:
        for k, v in (c.items() if isinstance(c, dict) else ()):
            if k not in ("evidence", "add_evidence", "title"):
                out |= {str(x) for x in (v if isinstance(v, list) else [v]) if isinstance(x, (str, int))} & known
    return out


def usage(folder, agent):
    """(turns, used): the agent's turns oldest first, as [(turn, shown ids)], and {id: the turns in which it was used}.
    An item is used in a turn when a ledger line caused by that turn's see line names it (sets, drops or links to it)."""
    sees = [r for r in ledger.lines(folder, see=True) if r.get("agent") == str(agent)]
    turns = [(n, set(r.get("ids") or [])) for n, r in enumerate(sees, 1)]
    turn_of = {r["seq"]: n for n, r in enumerate(sees, 1)}
    known = set().union(*(ids for _, ids in turns)) if turns else set()
    used = {}
    for row in ledger.lines(folder):
        if row.get("cause") in turn_of:
            for i in mentioned(row, known):
                used.setdefault(i, set()).add(turn_of[row["cause"]])
    return turns, used


def salience_rule(turns, used):
    """{id: salience} for every item the agent was shown. Start at NEUTRAL (0.5); each turn it was used adds RAISE (0.1);
    each turn past GRACE (2) of its latest run of turns shown in a row and not used (after its last use) takes DECAY
    (0.1). Kept within FLOOR (0.1) and 1, so a decayed item can still come back."""
    out = {}
    for i in sorted(set().union(*(ids for _, ids in turns)) if turns else ()):
        last_use, streak, before = max(used.get(i) or {0}), 0, None
        for n in reversed([n for n, ids in turns if i in ids]):
            if n <= last_use or (before is not None and n != before - 1):
                break
            streak, before = streak + 1, n
        score = NEUTRAL + RAISE * len(used.get(i) or ()) - DECAY * max(0, streak - GRACE)
        out[i] = round(min(1.0, max(FLOOR, score)), 3)
    return out


def score_salience(folder, agent="agent", scores=None):
    """Set salience in AGENT's window state: SCORES ({id: 0..1}, from any processor named under scores:), or by
    salience_rule from the ledger when none are given; seen moves up to the last turn an item was cited. Returns the
    salience map."""
    state = load_state(folder, agent)
    if scores is None:
        turns, used = usage(folder, agent)
        scores = salience_rule(turns, used)
        state["seen"].update({i: max(int(state["seen"].get(i) or 0), max(t)) for i, t in used.items()})
    state["salience"].update({str(i): min(1.0, max(0.0, float(v))) for i, v in scores.items()})
    save_state(folder, agent, state)
    return state["salience"]


def evict(folder, agent, ids):
    """Leave IDS out of AGENT's next recorded window; they come back the turn after. Window state only."""
    state = load_state(folder, agent)
    state["evicted"] = sorted(set(state["evicted"]) | {str(i) for i in ids})
    save_state(folder, agent, state)
    return state["evicted"]


# ---- archiving (section 6): out of board.yaml, kept and citable, and back

def archive_path(folder, id):
    return Path(folder).resolve() / ".graphboard" / "archive" / f"{SAFE.sub('_', str(id))}.yaml"


def refusal(item, agent):
    """Why AGENT may not archive ITEM (the raw item), or None. Pinned items, and goals and tasks it has not taken, are
    not an agent's to archive (section 6); it can only leave them out of its own window."""
    if str(item.get("pinned", "")).lower() in YES:
        return "it is pinned"
    said = item.get("takenBy") or []
    takers = {str(s).strip() for s in (said if isinstance(said, list) else str(said).split(",")) if str(s).strip()}
    if item["__type"] in ("goal", "task") and agent not in takers:
        return f"it is a {item['__type']} {agent} has not taken"
    return None


def archive(folder, id, agent, person=False, cause=None):
    """Move item ID out of board.yaml into .graphboard/archive/<id>.yaml, as AGENT, with an archive ledger line whose
    changes drop it (the item goes in the line too). PERSON: a person's archive, which no refusal applies to. Returns the
    ledger line; raises ValueError when refused or when dropping it would leave a problem (a link to it, say)."""
    import approval
    folder, id = Path(folder).resolve(), str(id)
    with approval.writing(folder):
        item = raw_items(folder).get(id)
        if item is None:
            raise ValueError(f"cannot archive {id}: not on the board")
        why = None if person else refusal(item, str(agent))
        if why:
            raise ValueError(f"refused: {agent} may not archive {id}: {why}")
        path = archive_path(folder, id)
        if path.exists():
            raise ValueError(f"cannot archive {id}: an archived item has that id; restore it first")
        body = {k: v for k, v in item.items() if k != "__type"}
        kept = {"id": id, "type": item["__type"], "item": body}
        done, new = approval.save(folder, [{"drop": id}], agent=agent, op="archive", activity="archive", cause=cause,
                                  archived=kept)
        if new:
            raise ValueError(f"cannot archive {id}: " + "; ".join(map(str, new)))
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(yaml.safe_dump({**kept, "seq": ledger.last(folder)["seq"]}, sort_keys=False, allow_unicode=True))
        return ledger.last(folder)


def restore(folder, id, agent=None, cause=None):
    """Put archived item ID back on the board, as AGENT (default the person), with a restore ledger line holding the
    board after (replay sets it). Raises ValueError if it is not archived, its id is taken, or it would add a problem."""
    import approval
    folder, id = Path(folder).resolve(), str(id)
    agent = agent or ledger.person(folder)
    with approval.writing(folder):
        path = archive_path(folder, id)
        if not path.is_file():
            raise ValueError(f"cannot restore {id}: not archived")
        kept = yaml.safe_load(path.read_text())
        if id in raw_items(folder):
            raise ValueError(f"cannot restore {id}: the board has an item with that id")
        approval.noticed(folder)
        before = graphboard.build(folder)["problems"]
        doc = yaml.safe_load(storage.of(folder).read() or "") or {}
        items = doc["items"] = doc.get("items") if isinstance(doc.get("items"), dict) else {}
        items[kept["type"]] = items.get(kept["type"]) or {}
        items[kept["type"]][id] = kept["item"]
        new = [p for p in graphboard.build(folder, doc)["problems"] if p not in before]
        if new:
            raise ValueError(f"cannot restore {id}: " + "; ".join(map(str, new)))
        text = yaml.dump(doc, Dumper=graphboard.Written, sort_keys=False, allow_unicode=True, width=120)
        line = ledger.append(folder, "restore", agent, "restore", cause=cause, item=id, archived_at=kept.get("seq"),
                             text=text, state=ledger.digest(text))
        storage.of(folder).write(text)
        path.unlink()
    import graph
    graph.export(folder)
    return line


# ---- retention habits (keeps.retention): none unless the board declares them

def rules(folder):
    """The board's keeps.retention rules, from its client.yaml only: [] unless it declares some."""
    try:
        keeps = (yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}).get("keeps") or {}
    except (OSError, yaml.YAMLError, AttributeError):
        keeps = {}
    found = keeps.get("retention") if isinstance(keeps, dict) else None
    return [r for r in found if isinstance(r, dict)] if isinstance(found, list) else []


def days(said):
    m = re.fullmatch(r"\s*(\d+)\s*d?\s*", str(said))
    if not m:
        raise ValueError(f"{said!r} is not an age such as 30d")
    return int(m[1])


def matches(item, match, today):
    """Whether ITEM (built) fits MATCH: type (one or a list) and older (an age such as 30d, by its date; an undated item
    is never older). Any other key: ValueError, so a rule never acts on what it does not understand."""
    unknown = set(match) - {"type", "older"}
    if unknown:
        raise ValueError(f"match: {', '.join(sorted(unknown))} is not understood here (type, older)")
    types = match.get("type")
    if types is not None and item["type"] not in ([str(t) for t in types] if isinstance(types, list) else [str(types)]):
        return False
    if "older" in match:
        when = dated(item)
        return bool(when) and (today - datetime.date.fromisoformat(when)).days > days(match["older"])
    return True


def retention(folder, actor="retention", agent="agent", today=None):
    """Apply the board's retention rules once, as ACTOR. evict: out of AGENT's next window (window state only);
    archive: as archive() does, with its refusals. Other operations (summarize, forget) are not done here. Returns
    lines saying what was done and what was refused or skipped."""
    folder, today = Path(folder).resolve(), today or datetime.date.today()
    out = []
    for n, rule in enumerate(rules(folder), 1):
        do, match = str(rule.get("do") or ""), rule.get("match") if isinstance(rule.get("match"), dict) else {}
        if do not in ("evict", "archive"):
            out.append(f"rule {n}: {do or 'nothing'} is not done here (evict, archive); skipped")
            continue
        try:
            hits = [i["id"] for i in graphboard.build(folder)["items"] if matches(i, match, today)]
        except ValueError as error:
            out.append(f"rule {n}: {error}; skipped")
            continue
        if do == "evict":
            if hits:
                evict(folder, agent, hits)
            out += [f"rule {n}: evicted {i} from {agent}'s next window" for i in hits]
            continue
        for i in hits:
            try:
                out.append(f"rule {n}: archived {i} (seq {archive(folder, i, actor)['seq']})")
            except ValueError as error:
                out.append(f"rule {n}: {error}")
    return out

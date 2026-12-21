"""The ledger: one line for every operation on a board, in order, kept in the board's Cognee dataset beside it
(storage.py). The board is what it holds now; the ledger is what happened.

    main    observe and decide lines (later act, archive, restore, forget, settings): seq 1, 2, ...
    see     see lines: what an agent was shown when it acted: seq "s1", "s2", ... Nothing here writes them since the
            window went (2026-12-21); boards that have them keep them, and their chain is still checked

A line: seq, at (local time with its offset), op, agent (who, taken from the connection, never from a request), activity
(what kind of doing), cause (the seq that set it off, or None), board (the folder's name), changes (when it carried
any), whatever more the writer keeps, then body_hash ("sha256:" and the hash of the canonical JSON of every other field
but prev) and, when the chain is on, prev (the hash of the previous line's body_hash and prev). The chain is over
hashes, never bodies, so a body can later be dropped (compaction, forget) and the chain still holds. See lines have
their own numbering, so a see line is never mistaken for a main one, and their own chain.

Settings: `ledger:` in the board's client.yaml, else in the instance's graphboard.yaml beside the board folders, else
these defaults (each a default the owner can change):

    compact: none      or {see: 90d}: see lines older than that lose their bodies (every 1000th see line looks) and
                       keep seq, at, op, agent, body_hash and prev, marked compacted. Observe, decide and act never are.
    chain: on          or off: whether each line carries the hash of the one before it.

Writers go through approval (one writer per board); this module only appends, reads, checks and replays."""

import contextlib
import datetime
import fcntl
import hashlib
import json
import re
import shutil
import tempfile
from pathlib import Path

import yaml

import storage

OPS = ("observe", "decide", "see", "archive", "restore", "forget", "settings", "act")
STUB = ("seq", "at", "op", "agent", "body_hash", "prev")       # what a line keeps when its body is dropped
DEFAULTS = {"compact": "none", "chain": "on"}
COMPACT_EVERY = 1000


def stream(see):
    return "see" if see else "main"


def digest(text):
    return "sha256:" + hashlib.sha256(text.encode()).hexdigest()


def canonical(body):
    return json.dumps(body, sort_keys=True, separators=(",", ":"), ensure_ascii=False, default=str)


def now():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def number(seq):
    """A seq as a number: 12 for 12 and for "s12"."""
    return int(str(seq).lstrip("s"))


# ---- settings

def settings(folder):
    """The ledger settings for the board in FOLDER: its own, over the instance's, over the defaults."""
    folder = Path(folder).resolve()
    found = dict(DEFAULTS)
    for path in (folder.parent / "graphboard.yaml", folder / "client.yaml"):
        try:
            said = (yaml.safe_load(path.read_text()) or {}).get("ledger")
        except (OSError, yaml.YAMLError, AttributeError):
            said = None
        if isinstance(said, dict):
            found.update(said)
    return found


def compaction(folder):
    """How many days a see line keeps its body, or None to keep it for ever."""
    said = settings(folder)["compact"]
    if said in (None, "none", False):
        return None
    days = said.get("see") if isinstance(said, dict) else None
    m = re.fullmatch(r"\s*(\d+)\s*d?\s*", str(days)) if days is not None else None
    if not m:
        raise ValueError(f"ledger.compact: {said!r} is none, or {{see: 90d}}")
    return int(m[1])


def chained(folder):
    """Whether new lines carry prev: on unless the settings say chain: off."""
    said = settings(folder)["chain"]
    said = {True: "on", False: "off"}.get(said, str(said).lower())     # YAML reads a bare on as true
    if said not in ("on", "off"):
        raise ValueError(f"ledger.chain: {said!r} is on or off")
    return said == "on"


def person(folder):
    """The person at this computer: graphboard.yaml beside the boards may map logins to names,
    people: {pete: {os_user: pete}}; otherwise "person"."""
    import getpass
    try:
        user = getpass.getuser()
    except (OSError, KeyError):
        user = ""
    try:
        people = (yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}).get("people") or {}
    except (OSError, yaml.YAMLError, AttributeError):
        people = {}
    for name, about in (people.items() if isinstance(people, dict) else ()):
        if isinstance(about, dict) and user and str(about.get("os_user")) == user:
            return str(name)
    return "person"


# ---- writing

def compact(folder, days, when=None):
    """Drop the bodies of see lines older than DAYS. Their seq, at, op, agent and hashes stay, so the chain holds."""
    cutoff = (when or datetime.datetime.now().astimezone()) - datetime.timedelta(days=days)
    kept = storage.of(folder)
    for row in kept.lines("see"):
        if not row.get("compacted") and datetime.datetime.fromisoformat(row["at"]) < cutoff:
            kept.set_line("see", number(row["seq"]), {**{k: row[k] for k in STUB if k in row}, "compacted": True})


@contextlib.contextmanager
def locked(folder):
    """Appends one at a time, across processes on this computer. Its own lock, so a writer holding the board's lock can
    append."""
    with open(storage.lock_file(folder, "ledger"), "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def append(folder, op, agent, activity, changes=None, cause=None, based_on=None, **extra):
    """Add one line to the board's ledger and return it."""
    folder = Path(folder).resolve()
    if op not in OPS:
        raise ValueError(f"no ledger op {op!r}; there is {', '.join(OPS)}")
    see = op == "see"
    kept = storage.of(folder)
    with locked(folder):
        for again in (False, True):
            before = last(folder, see) if not again else (kept.lines(stream(see)) or [None])[-1]
            n = number(before["seq"]) + 1 if before else 1
            body = {"seq": f"s{n}" if see else n, "at": now(), "op": op, "agent": str(agent), "activity": activity,
                    "cause": cause, "board": folder.name, **({"changes": changes} if changes is not None else {}),
                    **({"based_on": based_on} if based_on is not None else {}), **extra}
            body = json.loads(json.dumps(body, ensure_ascii=False, default=str))      # as it will read back
            line = {**body, "body_hash": digest(canonical(body))}
            if chained(folder):
                line["prev"] = digest(before["body_hash"] + before.get("prev", "") if before else "")
            try:
                kept.add_line(stream(see), n, line)
                break
            except storage.Gap:
                if again:
                    raise
        kept.put(f"last/{stream(see)}", line)
        days = compaction(folder) if see and n % COMPACT_EVERY == 0 else None
        if days is not None:
            compact(folder, days)
        return line


# ---- reading and checking

def lines(folder, since=None, see=False):
    """Every line of one kind, oldest first; SINCE: only those after that seq."""
    return storage.of(folder).lines(stream(see), number(since) if since is not None else 0)


def last(folder, see=False):
    """The latest line of one kind, or None. Kept beside the lines, so it is one read."""
    return storage.of(folder).get(f"last/{stream(see)}")


def state(folder):
    """The board's hash as the ledger last left it, or None if no line says."""
    found = last(folder)
    if found and "state" in found:
        return found["state"]
    return next((row["state"] for row in reversed(lines(folder)) if "state" in row), None)


def verify(folder):
    """(ok, problems): each body against its hash, each prev against the line before it, and seq in order. A line whose
    body was dropped (compacted, forgotten) passes when its hashes and place in the chain hold."""
    problems = []
    for see in (False, True):
        before = None
        for row in lines(folder, see=see):
            seq = row.get("seq")
            want = (number(before["seq"]) + 1) if before else 1
            if seq is None or number(seq) != want:
                problems.append(f"{stream(see)}: seq {seq} where {('s' if see else '') + str(want)} was due")
            if not (row.get("compacted") or row.get("forgotten")):
                body = {k: v for k, v in row.items() if k not in ("body_hash", "prev")}
                if digest(canonical(body)) != row.get("body_hash"):
                    problems.append(f"seq {seq}: its body does not match its body_hash")
            if "prev" in row:
                link = digest(before["body_hash"] + before.get("prev", "") if before else "")
                if row["prev"] != link:
                    problems.append(f"seq {seq}: prev does not match the line before it")
            before = row
    return not problems, problems


class Diverged(ValueError):
    def __init__(self, seq, why):
        super().__init__(f"seq {seq}: {why}")
        self.seq = seq


def replay(folder):
    """Rebuild the board's text from the ledger, starting from an empty board kept in memory for a copy of the folder
    (its sources and notes, so quotes still check), and return it. Raises Diverged naming the first line it could not
    reproduce."""
    import graphboard
    import history
    folder = Path(folder).resolve()
    skip = {".graphboard", "graph", "map.html"}
    rows = lines(folder)
    with tempfile.TemporaryDirectory() as tmp:
        copy = Path(tmp) / folder.name
        shutil.copytree(folder, copy, ignore=lambda d, names: [n for n in names if Path(d) == folder and n in skip])
        if (folder.parent / "graphboard.yaml").is_file():           # the instance's packs and the like
            shutil.copy(folder.parent / "graphboard.yaml", Path(tmp) / "graphboard.yaml")
        with storage.scratch(copy) as kept:
            return _replay(rows, copy, kept, graphboard, history)


def _replay(rows, copy, kept, graphboard, history):
    """The text the ledger's ROWS give, replayed in the scratch board COPY (its store KEPT)."""
    text, before, changes_of = "", {}, {}
    for row in rows:
        seq = row["seq"]
        before[seq] = text
        if row.get("compacted") or row.get("forgotten"):
            continue
        if "text" in row:                          # a hand edit, or the board as the ledger found it
            text = row["text"]
        elif row.get("op") == "decide" and row.get("activity") == "undo":
            if row.get("restores") not in before:
                raise Diverged(seq, "it undoes a save the ledger does not hold")
            text = before[row["restores"]]
        elif row.get("changes") is not None and "state" in row:
            asked = yaml.safe_load(row["changes_yaml"]) if "changes_yaml" in row else row["changes"]
            kept.write(text)
            with history.on(str(row["at"])[:10]):
                try:
                    _, new, _ = graphboard.edit_map(copy, asked, words=False)
                except ValueError as error:
                    new = [str(error)]
            if new:
                raise Diverged(seq, "its changes no longer apply: " + "; ".join(new))
            text = kept.read() or ""
        else:
            continue
        if row.get("state") and digest(text) != row["state"]:
            raise Diverged(seq, "the board after it is not the board that was saved")
    return text


# ---- showing

def shown(row):
    """A line for people and agents to read: the whole board a hand edit carries is said, not shown."""
    return {**row, "text": f"(the whole board, {len(row['text'])} characters)"} if "text" in row else row


def summary(row):
    """What a line did, in a few words."""
    import approval
    if row.get("compacted") or row.get("forgotten"):
        return "(body dropped)"
    out = []
    for key in ("queued", "approved", "rejected"):
        out += [f"{key} {e.get('id')}: {approval.describe(e['change'])}" for e in row.get(key) or [] if isinstance(e, dict) and "change" in e]
    if isinstance(row.get("merged"), dict):
        out.append(f"{row['merged']['change'].get('set')} is {row['merged'].get('into')}")
    if not out:
        out = [approval.describe(c) for c in row.get("changes") or [] if isinstance(c, dict)]
    if "change" in row and isinstance(row["change"], dict):
        out.append(approval.describe(row["change"]))
    if row.get("restores") is not None:
        out.append(f"undid seq {row['restores']}")
    out += [str(d) for d in row.get("done") or [] if not row.get("changes")]
    if "text" in row:
        out.append(f"the whole board ({len(row['text'])} characters)")
    return "; ".join(out)


def kind(row):
    """op/activity, as in decide/approve."""
    return f"{row['op']}/{row.get('activity') or ''}"


def line_text(row):
    cause = f" (cause {row['cause']})" if row.get("cause") is not None else ""
    return f"{str(row['seq']):>5}  {row['at']}  {kind(row)}  {row['agent']}{cause}  {summary(row)}".rstrip()

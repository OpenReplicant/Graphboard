"""The ledger: one line for every operation on a board, in order, kept beside board.yaml
(docs/boards-design-2026-12-11.md, section 2). board.yaml stays what the board holds now; the ledger is what happened.

    .graphboard/ledger/000001.jsonl       observe and decide lines (later act, archive, restore, forget, settings)
    .graphboard/ledger/see-000001.jsonl   see lines: what an agent's window held when it acted

A line: seq (1, 2, ... across segments), at (local time with its offset), op, agent (who, taken from the connection,
never from a request), activity (what kind of doing), cause (the seq that set it off, or None), board (the folder's
name), changes (when it carried any), whatever more the writer keeps, then body_hash ("sha256:" and the hash of the
canonical JSON of every other field but prev) and, when the chain is on, prev (the hash of the previous line's body_hash
and prev). The chain is over hashes, never bodies, so a body can later be dropped (compaction, forget) and the chain still
holds. See lines have their own numbering, written "s1", "s2", ..., so a see line is never mistaken for a main one, and
their own chain.

Settings: `ledger:` in the board's client.yaml, else in the instance's graphboard.yaml beside the board folders, else
these defaults (each a default the owner can change):

    rotate: 50 MB      a new segment once the current one passes this; "10 KB", or a count such as "1000 lines".
                       A closed segment is gzipped; the first line of a new one chains to the last of the one before.
    compact: none      or {see: 90d}: when a see segment rotates, see lines older than that lose their bodies and keep
                       seq, at, op, agent, body_hash and prev, marked compacted. Observe, decide and act never are.
    chain: auto        on, off, or auto: on when the board's client.yaml says shared: true, or when the folder is in a
                       git work tree with at least one remote (it may leave this machine); off otherwise, and off when
                       git is not there.

Writers go through approval (one writer per board, under .graphboard/write.lock); this module only appends, reads,
checks and replays."""

import contextlib
import datetime
import fcntl
import gzip
import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

import yaml

OPS = ("observe", "decide", "see", "archive", "restore", "forget", "settings", "act")
STUB = ("seq", "at", "op", "agent", "body_hash", "prev")       # what a line keeps when its body is dropped
DEFAULTS = {"rotate": "50 MB", "compact": "none", "chain": "auto"}
NAME = re.compile(r"(see-)?(\d{6})\.jsonl(\.gz)?")


def where(folder):
    return Path(folder) / ".graphboard" / "ledger"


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


def limit(said):
    """(bytes, lines) from "50 MB", "10 KB", "1000 lines" or a plain number of bytes; one of the two is None."""
    m = re.fullmatch(r"\s*(\d+(?:\.\d+)?)\s*(b|kb|mb|gb|lines?)?\s*", str(said).lower())
    if not m:
        raise ValueError(f"ledger.rotate: {said!r} is not a size such as 50 MB or a count such as 1000 lines")
    unit = m[2] or "b"
    if unit.startswith("line"):
        return None, max(1, int(float(m[1])))
    return max(1, int(float(m[1]) * {"b": 1, "kb": 1024, "mb": 1024 ** 2, "gb": 1024 ** 3}[unit])), None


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
    """Whether new lines carry prev. auto: on for a shared board, or one in a git work tree with a remote."""
    folder = Path(folder).resolve()
    said = settings(folder)["chain"]
    said = {True: "on", False: "off"}.get(said, str(said).lower())     # YAML reads a bare on as true
    if said in ("on", "off"):
        return said == "on"
    if said != "auto":
        raise ValueError(f"ledger.chain: {said!r} is on, off or auto")
    try:
        if (yaml.safe_load((folder / "client.yaml").read_text()) or {}).get("shared") is True:
            return True
    except (OSError, yaml.YAMLError, AttributeError):
        pass
    try:
        done = subprocess.run(["git", "-C", str(folder), "remote"], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return False                    # no git: the board stays on this machine as far as we can tell
    return done.returncode == 0 and bool(done.stdout.strip())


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


# ---- segments

def segments(folder, see=False):
    """The ledger's segment files of one kind, oldest first. A plain file wins over a .gz of the same number (a
    compression that stopped half way)."""
    found = {}
    for p in where(folder).glob("*.jsonl*"):
        m = NAME.fullmatch(p.name)
        if m and bool(m[1]) == see and (int(m[2]) not in found or not m[3]):
            found[int(m[2])] = p
    return [found[n] for n in sorted(found)]


def read(path):
    """The lines of one segment."""
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt", encoding="utf-8") as f:
        return [json.loads(l) for l in f if l.strip()]


def tail(path):
    """The last line of a segment, reading only its end."""
    if path.suffix == ".gz":
        rows = read(path)
        return rows[-1] if rows else None
    with open(path, "rb") as f:
        f.seek(0, 2)
        end, data = f.tell(), b""
        while end > 0:
            start = max(0, end - 8192)
            f.seek(start)
            data = f.read(end - start) + data
            end = start
            rows = data.rstrip(b"\n").split(b"\n")
            if len(rows) > 1 or start == 0:
                try:
                    return json.loads(rows[-1]) if rows[-1].strip() else None
                except json.JSONDecodeError:
                    raise ValueError(f"{path}: its last line is broken; mend or remove it by hand")
    return None


def head(path):
    if path.suffix == ".gz":
        rows = read(path)
        return rows[0] if rows else None
    with open(path, encoding="utf-8") as f:
        first = f.readline()
    return json.loads(first) if first.strip() else None


def full(path, last, rotate):
    """Has the open segment PATH, whose last line is LAST, reached the rotate setting?"""
    size, count = limit(rotate)
    if size is not None:
        return path.stat().st_size >= size
    first = head(path)
    return bool(first and last) and number(last["seq"]) - number(first["seq"]) + 1 >= count


def close(path):
    """Compress a segment that is done with: the .gz is complete before the plain file goes."""
    packed = path.with_name(path.name + ".gz")
    with open(path, "rb") as src, gzip.open(packed.with_name(packed.name + ".tmp"), "wb") as out:
        shutil.copyfileobj(src, out)
    packed.with_name(packed.name + ".tmp").replace(packed)
    path.unlink()


def compact(folder, days, when=None):
    """Drop the bodies of closed see lines older than DAYS. Their seq, at, op, agent and hashes stay, so the chain holds."""
    cutoff = (when or datetime.datetime.now().astimezone()) - datetime.timedelta(days=days)
    for path in segments(folder, see=True):
        if path.suffix != ".gz":
            continue
        rows, changed = read(path), False
        for i, row in enumerate(rows):
            if not row.get("compacted") and datetime.datetime.fromisoformat(row["at"]) < cutoff:
                rows[i] = {**{k: row[k] for k in STUB if k in row}, "compacted": True}
                changed = True
        if changed:
            temp = path.with_name(path.name + ".tmp")
            with gzip.open(temp, "wt", encoding="utf-8") as out:
                out.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in rows)
            temp.replace(path)


@contextlib.contextmanager
def locked(folder):
    """Appends one at a time, across processes. Its own lock file, so a writer holding the board's lock can append."""
    where(folder).mkdir(parents=True, exist_ok=True)
    with open(where(folder) / ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


# ---- writing

def append(folder, op, agent, activity, changes=None, cause=None, based_on=None, **extra):
    """Add one line to the board's ledger and return it."""
    folder = Path(folder).resolve()
    if op not in OPS:
        raise ValueError(f"no ledger op {op!r}; there is {', '.join(OPS)}")
    see = op == "see"
    rule = settings(folder)
    with locked(folder):
        found = segments(folder, see)
        path = found[-1] if found else None
        last = tail(path) if path else None
        n = number(last["seq"]) + 1 if last else 1
        body = {"seq": f"s{n}" if see else n, "at": now(), "op": op, "agent": str(agent), "activity": activity,
                "cause": cause, "board": folder.name, **({"changes": changes} if changes is not None else {}),
                **({"based_on": based_on} if based_on is not None else {}), **extra}
        body = json.loads(json.dumps(body, ensure_ascii=False, default=str))      # as it will read back
        line = {**body, "body_hash": digest(canonical(body))}
        if chained(folder):
            line["prev"] = digest(last["body_hash"] + last.get("prev", "") if last else "")
        if path is None or path.suffix == ".gz" or full(path, last, rule["rotate"]):
            if path is not None and path.suffix != ".gz":
                close(path)
            path = where(folder) / f"{'see-' if see else ''}{(number(NAME.fullmatch(path.name)[2]) if path else 0) + 1:06d}.jsonl"
            days = compaction(folder) if see and found else None
            if days is not None:
                compact(folder, days)
        with open(path, "a", encoding="utf-8") as f:
            f.write(json.dumps(line, ensure_ascii=False) + "\n")
        return line


# ---- reading and checking

def lines(folder, since=None, see=False):
    """Every line of one kind, oldest first; SINCE: only those after that seq."""
    out = [row for path in segments(folder, see) for row in read(path)]
    return [row for row in out if number(row["seq"]) > number(since)] if since is not None else out


def last(folder, see=False):
    found = segments(folder, see)
    return tail(found[-1]) if found else None


def state(folder):
    """The board's hash as the ledger last left it, or None if no line says."""
    found = last(folder)
    if found and "state" in found:
        return found["state"]
    return next((row["state"] for row in reversed(lines(folder)) if "state" in row), None)


def verify(folder):
    """(ok, problems): each body against its hash, each prev against the line before it, across segments, and seq in
    order. A line whose body was dropped (compacted, forgotten) passes when its hashes and place in the chain hold."""
    problems = []
    for see in (False, True):
        before = None
        for path in segments(folder, see):
            try:
                rows = read(path)
            except (OSError, ValueError, EOFError) as error:
                problems.append(f"{path.name}: cannot be read ({error})")
                break
            for row in rows:
                seq = row.get("seq")
                want = (number(before["seq"]) + 1) if before else 1
                if seq is None or number(seq) != want:
                    problems.append(f"{path.name}: seq {seq} where {('s' if see else '') + str(want)} was due")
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
    """Rebuild board.yaml's text from the ledger, starting from an empty board in a copy of the folder (its sources and
    notes, so quotes still check), and return it. Raises Diverged naming the first line it could not reproduce."""
    import graphboard
    import history
    import storage
    folder = Path(folder).resolve()
    skip = {"board.yaml", "map.yaml", ".graphboard", "graph", "map.html"}
    with tempfile.TemporaryDirectory() as tmp:
        copy = Path(tmp) / folder.name
        shutil.copytree(folder, copy, ignore=lambda d, names: [n for n in names if Path(d) == folder and n in skip])
        if (folder.parent / "graphboard.yaml").is_file():           # the instance's store, packs and the like
            shutil.copy(folder.parent / "graphboard.yaml", Path(tmp) / "graphboard.yaml")
        kept = storage.of(copy)
        text, before, changes_of = "", {}, {}
        for row in lines(folder):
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
                        _, new, _ = graphboard.edit_map(copy, asked, export=False)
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


def from_old(entry):
    """An entry of the old .graphboard/log.jsonl, shaped like a ledger line (with no seq and no hashes)."""
    import approval
    op, activity = approval.ACTIONS.get(entry.get("action"), ("observe", entry.get("action")))
    return {"seq": None, "at": entry.get("at"), "op": op, "agent": "?", "activity": activity,
            **{k: v for k, v in entry.items() if k not in ("at", "action")}}

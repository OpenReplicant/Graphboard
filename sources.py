"""Sources that stay where they are: a folder or git repository outside the board, read in place.

A person names them in client.yaml, and a board cites them without copying:

    sources: {code: ~/Projects/thing}          stated | code:src/a.py:L3-L5@1f0c9a2b7d4e | "words from those lines"

After @ is the fingerprint of the cited lines, added when the claim is saved. When the lines no longer match, the claim
is stale: kept, shown as stale, and not a problem with the board. watch() notices that a source changed and encodes it
again; each such write names its cause."""

import ast
import hashlib
import re
import subprocess
import time
from pathlib import Path

import yaml

LOCATOR = re.compile(r"^([A-Za-z][\w-]*):(.+?):L(\d+)(?:-L?(\d+))?(?:@([0-9a-f]{12}))?$")
SECRET = re.compile(r"(^|/)(\.|[^/]*(secret|credential)[^/]*$|[^/]*\.(pem|key)$)", re.I)    # and anything hidden
MOST = 2000                  # files from one source
LARGEST = 1_000_000          # bytes


def named(folder):
    """{name: where it is} from the board's client.yaml."""
    try:
        found = (yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}).get("sources") or {}
        return {str(n): Path(str(p)).expanduser().resolve() for n, p in found.items()}
    except (OSError, yaml.YAMLError, AttributeError):
        return {}


def inside(root, path):
    """The file PATH under ROOT, or None: outside it, hidden, a likely secret, too large or not there."""
    target = (root / path).resolve()
    if not target.is_relative_to(root) or SECRET.search(target.relative_to(root).as_posix()):
        return None
    return target if target.is_file() and target.stat().st_size <= LARGEST else None


def files(root):
    """The files of a source: what git would track, or every file."""
    listed = subprocess.run(["git", "-C", str(root), "ls-files", "-co", "--exclude-standard"], capture_output=True, text=True)
    names = (listed.stdout.splitlines() if listed.returncode == 0
             else [p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()])
    return [n for n in sorted(names) if inside(root, n)][:MOST]


def fingerprint(lines):
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()[:12]


def cited(folder, source):
    """For a locator into a named source: (the cited lines or None if gone, fingerprint claimed). Otherwise None."""
    m = LOCATOR.match(source)
    root = named(folder).get(m[1]) if m else None
    if root is None:
        return None
    path = inside(root, m[2])
    first, last = int(m[3]), int(m[4] or m[3])
    lines = path.read_text(errors="replace").splitlines()[first - 1:last] if path and first > 0 else []
    return lines or None, m[5]


def pinned(folder, source):
    """SOURCE with the fingerprint of what it cites now, if it names a source and has none."""
    found = cited(folder, source)
    return f"{source}@{fingerprint(found[0])}" if found and found[0] and not found[1] else source


def stamp(folder):
    """Changes when any named source does."""
    marks = [f"{name}/{n}:{(root / n).stat().st_mtime_ns}" for name, root in sorted(named(folder).items())
             if root.is_dir() for n in files(root)]
    return hashlib.sha256("\n".join(marks).encode()).hexdigest()[:12] if marks else ""


def encode(folder):
    """Changes that put each Python and Markdown file of each source in the board, citing its first telling line where it
    lives. Reads, never copies. A file already there with the same line says nothing; one now gone is left, stale."""
    import graphboard
    current = {i["id"]: i for i in graphboard.build(folder)["items"]}
    changes = []
    for name, root in sorted(named(folder).items()):
        for path in files(root):
            if not path.endswith((".py", ".md")):
                continue
            text = (root / path).read_text(errors="replace")
            says = None
            if path.endswith(".py"):
                try:
                    says = (ast.get_docstring(ast.parse(text)) or "").strip().split("\n")[0]
                except (SyntaxError, ValueError):
                    pass
            lines = text.splitlines()
            says = says or next((l.strip() for l in lines if l.strip() and not l.startswith("#!")), "")
            n = next((n for n, l in enumerate(lines, 1) if says and says in l), None)
            if not n or '"' in says:
                continue
            slug = graphboard.slugify(f"{name}-{path}")[:48] + "-" + hashlib.sha1(f"{name}:{path}".encode()).hexdigest()[:4]
            line = pinned(folder, f"{name}:{path}:L{n}")
            old = current.get(slug)
            if old and any(e["source"] == line and e["status"] == "found" for e in old["evidence"]):
                continue
            fields = {"title": f"{name}: {path}", "description": says.lstrip("# ")[:300],
                      "evidence": [f'stated | {line} | "{says}"']}
            changes.append({"set": slug, **({} if old else {"type": "document"}), **fields})
    if changes and "document" not in graphboard.build(folder)["style"]["types"]:
        changes.insert(0, {"define_type": "document", "note": "a file in a source that stays where it is"})
    return changes


def look(folder, seen=None, agent=None):
    """One look: if the sources differ from SEEN, encode them. Returns (mark, lines). What was seen is a ledger line,
    and the changes it led to name it as their cause. The chain ends here: a source may not hold the board, so what
    this writes cannot set it off again. AGENT: who started the watch."""
    import approval
    folder = Path(folder).resolve()
    held = named(folder)
    if not held:
        raise ValueError("client.yaml names no sources:  sources: {name: folder}")
    for name, root in held.items():
        if not root.is_dir():
            raise ValueError(f"source {name}: no folder at {root}")
        if folder.is_relative_to(root) or root.is_relative_to(folder):
            raise ValueError(f"source {name} holds the board, or the board holds it: watching it would feed itself")
    mark = stamp(folder)
    if mark == seen:
        return mark, []
    changes = encode(folder)
    stale = stale_claims(folder)
    lines = []
    if changes or stale:
        saw = approval.log(folder, "observed", agent, done=[f"sources changed: {len(changes)} changes, {len(stale)} stale claims"],
                           sources=sorted(held), mark=mark)
        lines = approval.submit(folder, changes, agent=agent, activity="watch", cause=saw["seq"]) if changes else []
        stale = stale_claims(folder)
    return mark, lines + [f"stale: {item} cites {source}" for item, source in stale]


def stale_claims(folder):
    """[(item, locator)] whose cited lines have changed."""
    import graphboard
    return [(i["id"], e["source"]) for i in graphboard.build(folder)["items"]
            for e in [*i["evidence"], *i["edge_proof"].values()] if e["status"] == "stale"]


def watch(folder, every=2.0, once=False, agent=None):
    seen = None
    while True:
        seen, lines = look(folder, seen, agent)
        for line in lines:
            print(line, flush=True)
        if once:
            return
        time.sleep(every)

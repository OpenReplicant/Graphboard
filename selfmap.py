"""graphboard's board of itself: a software board built from its own code, and refreshed when the code changes. What was added
by hand or by the agent (slots, options, notes, other links) is kept."""

import ast
import importlib.util
import shutil
import subprocess
from pathlib import Path

import yaml

import graphboard
import storage

SUFFIXES = {".py", ".html", ".js", ".yaml", ".md", ".sh"}   # selfruntime.yaml among them
SKIP = ("vendor/", "examples/", "mockups/", "docs/")
FROM_CODE = ("imports", "reads")


def extractor():
    spec = importlib.util.spec_from_file_location("python_map", graphboard.PACKS / "software" / "scripts" / "python_map.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def copy_code(folder, source):
    names = subprocess.run(["git", "-C", str(source), "ls-files", "-co", "--exclude-standard"],
                           capture_output=True, text=True, check=True).stdout.splitlines()
    target = folder / "material" / "code"
    shutil.rmtree(target, ignore_errors=True)
    for name in names:
        path = source / name
        if path.suffix in SUFFIXES and not name.startswith(SKIP) and path.is_file() and not path.is_symlink():
            (target / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target / name)


def purpose(path):
    """A module's first docstring line, and the line it is on."""
    try:
        tree = ast.parse(path.read_text(errors="replace"))
        text = ast.get_docstring(tree)
    except (SyntaxError, OSError):
        return None
    if not text:
        return None
    first = text.strip().splitlines()[0]
    lines = path.read_text(errors="replace").splitlines()
    n = next((n for n, l in enumerate(lines, 1) if first in l), None)
    return (first, n) if n else None


def moved(folder, line):
    """An evidence line, pointed at where its quote now is; None if the code no longer says it."""
    m = graphboard.EVIDENCE.match(line)
    if not m or not m[2].startswith("material/code/") or graphboard.verify(folder, m[2], m[3]) == "found":
        return line
    cited = graphboard.CITED.match(m[2])
    path = folder / cited[1]
    wanted = graphboard.squash(m[3].removeprefix('"').removesuffix('"'))
    if path.is_file() and wanted:
        for n, text in enumerate(path.read_text(errors="replace").splitlines(), 1):
            if wanted in graphboard.squash(text):
                return f"{m[1]} | {cited[1]}:L{n} | {m[3]}"
    return None


def claude_help():
    claude = shutil.which("claude")
    if not claude:
        return ""
    try:
        return subprocess.run([claude, "--help"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def runtime(folder, help_text):
    """Changes for what runs and what can be chosen or tuned (selfruntime.yaml), each citing the line that says so."""
    spec = folder / "material" / "code" / "selfruntime.yaml"
    if not spec.is_file():
        return []
    saved = folder / "material" / "runtime" / "claude-help.txt"
    if help_text:
        saved.parent.mkdir(parents=True, exist_ok=True)
        saved.write_text(help_text)

    def cite(path, text):
        target = folder / path
        if target.is_file():
            for n, line in enumerate(target.read_text(errors="replace").splitlines(), 1):
                if text in line:
                    return f'stated | {path}:L{n} | "{text}"'
        return None

    out = []
    for entry in yaml.safe_load(spec.read_text()) or []:
        entry = dict(entry)
        code, said, also = entry.pop("code", None), entry.pop("help", None), entry.pop("help_also", None)
        main = cite(f"material/code/{code[0]}", code[1]) if code else cite("material/runtime/claude-help.txt", said)
        if not main:
            continue
        other = also and cite("material/runtime/claude-help.txt", also)
        change = {"set": entry.pop("id"), **entry, "evidence": [main, *([other] if other else [])]}
        known = [k for k in ("value", "default") if k in change]
        if known:
            change["proof"] = {k: main for k in known}
        out.append(change)
    return out


def refresh(folder, source=graphboard.HERE, help_text=None, agent=None):
    """Build or update the self board in FOLDER from the code in SOURCE. Returns a line saying what it holds."""
    folder, source = Path(folder), Path(source)
    if not folder.exists():
        graphboard.new_client(folder.parent, folder.name, pack="software")
    folder = folder.resolve()
    copy_code(folder, source)
    found = extractor().changes(folder)
    kept_in = storage.of(folder)
    doc = yaml.safe_load(kept_in.read() or "") or {"domain": "self"}
    items = doc.get("items") or {}
    old = {str(n): (t, f or {}) for t, g in items.items() for n, f in (g or {}).items()}
    new = {}
    for g in (c for c in found if "set" in c):
        name = g["set"]
        kept = dict(old.get(name, (None, {}))[1])
        for relation in FROM_CODE:
            kept.pop(relation, None)
        kept.update({k: v for k, v in g.items() if k not in ("set", "type", "evidence")})
        kept["from"] = "code"
        evidence = list(g["evidence"])
        says = purpose(folder / "material" / "code" / g["title"]) if g["type"] == "module" else None
        if says:
            kept["description"] = says[0]
            evidence.append(f'stated | material/code/{g["title"]}:L{says[1]} | "{says[0]}"')
        evidence += [e for e in (moved(folder, e) for e in graphboard.many(kept.get("evidence"))) if e]
        kept["evidence"] = list(dict.fromkeys(evidence))
        new[name] = (g["type"], kept)
    for name, (type_, fields) in old.items():
        if name not in new and fields.get("from") not in ("code", "runtime"):
            evidence = [e for e in (moved(folder, e) for e in graphboard.many(fields.get("evidence"))) if e]
            new[name] = (type_, {**fields, "evidence": evidence or ["recalled | model | its quote is no longer in the code"]})
    running = runtime(folder, claude_help() if help_text is None else help_text)
    present = set(new) | {c["set"] for c in running} | {n for n, (_, f) in old.items() if f.get("from") not in ("code", "runtime")}
    for change in running:
        name, type_ = change["set"], change["type"]
        kept = dict(old.get(name, (None, {}))[1])
        fields = {k: v for k, v in change.items() if k not in ("set", "type", "evidence", "proof")}
        for key in ("needs", "partOf", "fills", "paramOf"):   # only what is actually there
            if key in fields:
                there = [t for t in graphboard.many(fields[key]) if t in present]
                fields[key] = there if len(there) > 1 else there[0] if there else None
        mine = {k: v for k, v in (kept.get("proof") or {}).items() if k == "value"}   # a value the user set stays
        kept.update({k: v for k, v in fields.items() if v is not None})
        kept["from"] = "runtime"
        kept["proof"] = {**(change.get("proof") or {}), **mine}
        if not kept["proof"]:
            del kept["proof"]
        kept["evidence"] = change["evidence"]
        new[name] = (type_, kept)
    gone = set(old) - set(new)
    for _, fields in new.values():
        for key, value in list(fields.items()):
            if key not in ("title", "description", "evidence") and set(graphboard.many(value)) & gone:
                rest = [v for v in graphboard.many(value) if v not in gone]
                if rest:
                    fields[key] = rest
                else:
                    del fields[key]
    grouped = {}
    for name, (type_, fields) in new.items():
        grouped.setdefault(type_, {})[name] = fields
    asks = [{"about": c["about"], "ask": c["ask"]} for c in found if "ask" in c]
    mine = [q for q in doc.get("questions") or [] if not (q.get("ask", "").startswith("Which ") and " line " in q.get("ask", ""))
            and q.get("about", "") not in gone]
    doc["items"], doc["questions"] = grouped, mine + asks
    problems = graphboard.build(folder, doc)["problems"]
    if problems:
        raise ValueError("the self board was not updated: " + "; ".join(problems[:5]))
    import approval
    approval.put(folder, yaml.safe_dump(doc, sort_keys=False, allow_unicode=True, width=120), agent, activity="self")
    import graph
    graph.export(folder)
    return f"{len(new)} items from {source}" + (f", {len(gone)} gone" if gone else "")

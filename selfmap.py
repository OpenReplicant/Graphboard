"""mapkit's map of itself: a software map built from its own code, and refreshed when the code changes. What was added
by hand or by the agent (slots, options, notes, other links) is kept."""

import ast
import importlib.util
import shutil
import subprocess
from pathlib import Path

import yaml

import mapkit

SUFFIXES = {".py", ".html", ".js", ".yaml", ".md", ".sh"}
SKIP = ("vendor/", "examples/", "mockups/", "docs/")
FROM_CODE = ("imports", "reads")


def extractor():
    spec = importlib.util.spec_from_file_location("python_map", mapkit.PACKS / "software" / "scripts" / "python_map.py")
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
    m = mapkit.EVIDENCE.match(line)
    if not m or not m[2].startswith("material/code/") or mapkit.verify(folder, m[2], m[3]) == "found":
        return line
    cited = mapkit.CITED.match(m[2])
    path = folder / cited[1]
    wanted = mapkit.squash(m[3].removeprefix('"').removesuffix('"'))
    if path.is_file() and wanted:
        for n, text in enumerate(path.read_text(errors="replace").splitlines(), 1):
            if wanted in mapkit.squash(text):
                return f"{m[1]} | {cited[1]}:L{n} | {m[3]}"
    return None


def refresh(folder, source=mapkit.HERE):
    """Build or update the self map in FOLDER from the code in SOURCE. Returns a line saying what it holds."""
    folder, source = Path(folder), Path(source)
    if not folder.exists():
        mapkit.new_client(folder.parent, folder.name, pack="software")
    folder = folder.resolve()
    copy_code(folder, source)
    found = extractor().changes(folder)
    path = folder / "map.yaml"
    doc = (yaml.safe_load(path.read_text()) if path.exists() else None) or {"domain": "self"}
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
        evidence += [e for e in (moved(folder, e) for e in mapkit.many(kept.get("evidence"))) if e]
        kept["evidence"] = list(dict.fromkeys(evidence))
        new[name] = (g["type"], kept)
    for name, (type_, fields) in old.items():
        if name not in new and fields.get("from") != "code":
            evidence = [e for e in (moved(folder, e) for e in mapkit.many(fields.get("evidence"))) if e]
            new[name] = (type_, {**fields, "evidence": evidence or ["recalled | model | its quote is no longer in the code"]})
    gone = set(old) - set(new)
    for _, fields in new.values():
        for key, value in list(fields.items()):
            if key not in ("title", "description", "evidence") and set(mapkit.many(value)) & gone:
                rest = [v for v in mapkit.many(value) if v not in gone]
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
    problems = mapkit.build(folder, doc)["problems"]
    if problems:
        raise ValueError("the self map was not updated: " + "; ".join(problems[:5]))
    path.write_text(yaml.safe_dump(doc, sort_keys=False, allow_unicode=True, width=120))
    import graph
    graph.export(folder)
    return f"{len(new)} items from {source}" + (f", {len(gone)} gone" if gone else "")

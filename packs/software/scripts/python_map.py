#!/usr/bin/env python3
"""Changes for a software board, from the source files saved under FOLDER/material/code: modules, the data files they
name, imports and reads, each with the line it was read from. Prints the changes as JSON (which is YAML).

    python_map.py FOLDER | graphboard.py edit FOLDER

It sees only what the text says: `import x` and `from x import`, and a file's name in quotes. Names built at run time
are missed. Where a quoted name fits several files and the line does not say which, it asks."""
import ast
import json
import re
import sys
from pathlib import Path


def slug(rel):
    return re.sub(r"[^A-Za-z0-9]+", "-", rel).strip("-")


def changes(folder):
    root = Path(folder) / "material" / "code"
    files = sorted(p for p in root.rglob("*") if p.is_file())
    code = [p for p in files if p.suffix == ".py"]
    modules = {p.stem: p for p in code}
    found, asks = {}, []

    def node(path):
        rel = path.relative_to(root).as_posix()
        if path not in found:
            first = (path.read_text(errors="replace").splitlines() or [""])
            n, text = next(((n, l) for n, l in enumerate(first, 1) if l.strip()), (1, ""))
            found[path] = {"set": slug(rel), "type": "module" if path.suffix == ".py" else "datafile", "title": rel,
                           "evidence": [f'stated | material/code/{rel}:L{n} | "{text.strip()}"'], "links": {}}
        return found[path]

    def link(path, relation, target, line_number, text):
        item = node(path)
        item["links"].setdefault(relation, set()).add(node(target)["set"])
        rel = path.relative_to(root).as_posix()
        proof = f'stated | material/code/{rel}:L{line_number} | "{text.strip()}"'
        if proof not in item["evidence"]:
            item["evidence"].append(proof)

    for path in code:
        node(path)
        lines = path.read_text(errors="replace").splitlines()
        tree = ast.parse("\n".join(lines))
        for n in ast.walk(tree):
            names = [a.name for a in n.names] if isinstance(n, ast.Import) else [n.module] if isinstance(n, ast.ImportFrom) and n.module else []
            for name in names:
                target = modules.get(name.split(".")[-1]) or modules.get(name.split(".")[0])
                if target and target != path:
                    link(path, "imports", target, n.lineno, lines[n.lineno - 1])
            if isinstance(n, ast.Constant) and isinstance(n.value, str):
                named = [f for f in files if f.suffix != ".py" and f.name == n.value]
                if len(named) > 1:  # several files share the name: keep those whose folders the line also names
                    line = lines[n.lineno - 1]
                    fits = [f for f in named if f.parent != root and all(f'"{part}"' in line for part in f.relative_to(root).parts[:-1])]
                    if len(fits) == 1:
                        named = fits
                    else:
                        node(path)
                        rel = path.relative_to(root).as_posix()
                        asks.append({"ask": f"Which {n.value} does {rel} line {n.lineno} read? " +
                                     ", ".join(f.relative_to(root).as_posix() for f in named), "about": slug(rel)})
                        named = []
                for other in named:
                    link(path, "reads", other, n.lineno, lines[n.lineno - 1])
    out = []
    for item in found.values():
        links = item.pop("links")
        out.append({**item, **{r: sorted(t) for r, t in links.items()}})
    return out + asks


if __name__ == "__main__":
    json.dump(changes(sys.argv[1]), sys.stdout, indent=1)

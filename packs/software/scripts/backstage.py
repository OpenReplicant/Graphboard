#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "pyyaml",
#   "rdflib==7.6.0",
#   # 2.10.0 drops JSON records whose keys differ from their siblings' (morph-kgc#393, fixed in #394, not released)
#   "morph-kgc @ git+https://github.com/morph-kgc/morph-kgc@85933595633297adb91c93761699b0f455291f4f",
# ]
# ///
"""A software board from Backstage catalog files (catalog-info.yaml) saved under FOLDER/material/catalog: systems,
components, APIs, resources, groups and people, and the relations the catalog states, each with the line it was read
from. Prints the board's RDF (N-Triples) for graph.changes_from_rdf.

    backstage.py FOLDER

What becomes what is the mapping, mappings/backstage.yarrrml.yaml, run by Morph-KGC. This script does the part a
mapping cannot: it reads the YAML with its line numbers, resolves each entity reference ('component:default/x', or a
bare name whose kind the field implies) to the item it names, and gives a thing that is named but not described an
item cited from the line that names it. A Location's targets are not followed: save the files it points to."""
import json
import os
import re
import sys
import tempfile
from pathlib import Path

import yaml

MAPPING = Path(__file__).resolve().parent.parent / "mappings" / "backstage.yarrrml.yaml"
# spec field: the kind a bare name in it means (the descriptor format)
FIELDS = {"system": "system", "domain": "domain", "subcomponentOf": "component", "parent": "group", "owner": "group",
          "dependsOn": "component", "dependencyOf": "component", "providesApis": "api", "consumesApis": "api",
          "memberOf": "group"}
KINDS = {"component", "system", "domain", "api", "resource", "group", "user"}    # the kinds the mapping types


def slug(name):
    return re.sub(r"[^A-Za-z0-9]+", "-", name).strip("-")


def ref(text, kind):
    """'component:default/x', 'group:x', 'x' -> (kind, name)."""
    text = str(text)
    if ":" in text:
        kind, text = text.split(":", 1)
    return kind.lower(), text.rsplit("/", 1)[-1]


def documents(path):
    """Each YAML document in PATH with the line each key and list entry is on: [(data, {(keys...): line})]."""
    text = path.read_text(errors="replace")
    out = []
    for node in yaml.compose_all(text, Loader=yaml.SafeLoader):
        lines = {}

        def walk(n, at):
            if isinstance(n, yaml.MappingNode):
                for k, v in n.value:
                    lines[at + (k.value,)] = k.start_mark.line + 1
                    walk(v, at + (k.value,))
            elif isinstance(n, yaml.SequenceNode):
                for i, v in enumerate(n.value):
                    lines[at + (i,)] = v.start_mark.line + 1
                    walk(v, at + (i,))
        walk(node, ())
        out.append((yaml.SafeLoader(yaml.serialize(node)).get_single_data() if node else None, lines))
    return out, text.splitlines()


def records(folder):
    """The catalog's entities as the mapping's records, references resolved, every line cited."""
    root = Path(folder) / "material" / "catalog"
    files = sorted(p for p in root.rglob("*") if p.is_file() and p.suffix in (".yaml", ".yml"))
    found, cites = {}, {}

    def cite(key, path, lines, n):
        proof = f'stated | material/catalog/{path.relative_to(root).as_posix()}:L{n} | "{lines[n - 1].strip()}"'
        cites.setdefault(key, [])
        if proof not in cites[key]:
            cites[key].append(proof)

    for path in files:
        docs, lines = documents(path)
        for data, at in docs:
            if not isinstance(data, dict) or not str(data.get("apiVersion", "")).startswith("backstage.io/"):
                continue
            kind, meta, spec = str(data.get("kind", "")).lower(), data.get("metadata") or {}, data.get("spec") or {}
            if kind not in KINDS or not meta.get("name") or (kind, str(meta["name"])) in found:
                continue    # a kind the board has no type for, unnamed, or described twice: the first is kept
            key = (kind, str(meta["name"]))
            cite(key, path, lines, at.get(("metadata", "name"), 1))
            refs = {}
            for field, default in FIELDS.items():
                values = spec.get(field)
                for i, value in enumerate(values if isinstance(values, list) else [values] if values else []):
                    target = ref(value, default)
                    refs.setdefault(field, []).append(target)
                    n = at.get(("spec", field, i)) or at.get(("spec", field), 1)
                    cite(target, path, lines, n)                         # names it
                    cite(target if field == "dependencyOf" else key, path, lines, n)    # states the relation
            found[key] = {"kind": kind, "type": spec.get("type"), "title": str(meta.get("title") or key[1]),
                          "description": " ".join(str(meta["description"]).split()) if meta.get("description") else None,
                          "refs": refs}
    keys = {k for k in set(found) | set(cites) if k[0] in KINDS}
    shared = {n for k, n in keys if sum(1 for _, m in keys if m == n) > 1}
    name = lambda key: slug(f"{key[0]}-{key[1]}" if key[1] in shared else key[1])   # one name, two kinds: say which
    out = []
    for key in sorted(keys):
        one = found.get(key) or {"kind": key[0], "type": None, "title": key[1], "description": None, "refs": {}}
        refs = one.pop("refs")
        out.append({**one, "slug": name(key), "evidence": cites.get(key, []),
                    "spec": {f: [name(t) for t in ts] for f, ts in refs.items()}})
    return out


def rdf(folder):
    import morph_kgc
    with tempfile.TemporaryDirectory() as work:
        Path(work, "catalog.json").write_text(json.dumps(records(folder)))
        here = os.getcwd()
        os.chdir(work)      # the mapping's source is catalog.json, read from the working folder
        try:
            g = morph_kgc.materialize(f"[CONFIGURATION]\nlogging_level: WARNING\n[backstage]\nmappings: {MAPPING}\n")
        finally:
            os.chdir(here)
    return g.serialize(format="nt")


if __name__ == "__main__":
    sys.stdout.write(rdf(sys.argv[1]))

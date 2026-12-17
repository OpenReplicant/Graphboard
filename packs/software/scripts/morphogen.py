"""The board as Morphogen's artifacts (Morphogen docs/artifacts.md, apiVersion morphogen/v1): a Map of what the system
is and a Catalog of the options for its slots, or, on a board marked as a blueprint, a Blueprint of what it should be.
Writes the files and prints what it wrote and what it left out.

    morphogen.py FOLDER

Where the files go: `morphogen_out` in FOLDER/client.yaml (a folder, relative to FOLDER or absolute: the governed
system's repository, where the files live beside its code), else FOLDER/graph/morphogen. It writes morphogen.yaml (a
Location naming the others) and map.yaml and catalog.yaml, or blueprint.yaml; nothing else there is touched.

A board is a blueprint when client.yaml says  morphogen_kind: blueprint  (and  morphogen_from: MAP  for the map it
starts from). What becomes what:

| The board | The files |
|---|---|
| system | a cell of kind system |
| service, library, module, process | a cell of kind component, its type the item's type |
| datafile | a cell of kind resource |
| interface | an interface |
| slot | a Catalog role; in a Blueprint, a cell open to choice (`choose`) among the catalog's options |
| option | a Catalog option (`fills` the slot it would fill) |
| partOf, provides, calls and needs, ownedBy | in, provides, consumes, owner (group:default/X or user:default/X) |
| description, lifecycle, location (or path), type fields | the same fields |
| a `morphogen:` mapping on an item | its rules (spec.morphogen), as a person marked them; never inferred here |
| a `requirements:` list on an item (blueprint) | requirements about that item, as the format writes them |
| evidence lines | evidence: trust, source, quote |

Groups and people are owners, not cells. Anything else (catalog, parameter, port, connection, other packs' types) is
left out and named in the output. The board's own words come from the board as graphboard builds it; the nested
`morphogen:` and `requirements:` mappings, which a board's fields do not keep, from the board's YAML on stdin."""
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
import graphboard  # noqa: E402

API = "morphogen/v1"
COMPONENT_TYPES = {"service", "library", "module", "process"}
OWNERS = {"group": "group", "person": "user"}


def name(slug):
    return re.sub(r"[^a-z0-9._-]+", "-", str(slug).lower()).strip("-._") or "x"


def evidence(item):
    out = []
    for e in item["evidence"]:
        quote = e["quote"]
        if len(quote) >= 2 and quote[0] == quote[-1] == '"':
            quote = quote[1:-1]
        out.append({"trust": e["trust"], "source": e["source"], "quote": quote})
    return out


def raw_items(doc):
    return {str(slug): fields for group in (doc.get("items") or {}).values() for slug, fields in (group or {}).items()
            if isinstance(fields, dict)}


def export(folder, doc):
    """(documents by file name, what was left out) for the board in FOLDER whose YAML is DOC."""
    folder = Path(folder)
    built = graphboard.build(folder, doc)
    items = {i["id"]: i for i in built["items"]}
    raw = raw_items(doc)
    info = yaml.safe_load((folder / "client.yaml").read_text()) or {}
    system = name(doc.get("domain") or info.get("name") or folder.name)
    blueprint = info.get("morphogen_kind") == "blueprint"

    def ref(slug):
        other = items.get(slug)
        kind = OWNERS.get(other["type"]) if other else None
        return f"{kind}:default/{name(slug)}" if kind else name(slug)

    def common(item):
        out = {"name": name(item["id"])}
        f = item["fields"]
        if f.get("description"):
            out["description"] = str(f["description"])
        rel = item["rel"]
        if rel.get("partOf"):
            out["in"] = name(rel["partOf"][0])
        if rel.get("ownedBy"):
            out["owner"] = ref(rel["ownedBy"][0])
        if f.get("lifecycle"):
            out["lifecycle"] = str(f["lifecycle"])
        return out

    def links(item, out):
        rel = item["rel"]
        if rel.get("provides"):
            out["provides"] = [name(t) for t in rel["provides"]]
        consumes = [name(t) for t in rel.get("calls", []) + rel.get("needs", [])]
        if consumes:
            out["consumes"] = consumes
        return out

    def finish(item, out):
        rules = raw.get(item["id"], {}).get("morphogen")
        if isinstance(rules, dict) and rules:
            out["morphogen"] = rules
        if ev := evidence(item):
            out["evidence"] = ev
        return out

    cells, interfaces, roles, options, requirements, left = [], [], [], [], [], []
    for item in sorted(items.values(), key=lambda i: i["id"]):
        t = item["type"]
        if t in OWNERS:
            continue
        if t in ("system", "datafile") or t in COMPONENT_TYPES:
            out = common(item)
            out["kind"] = {"system": "system", "datafile": "resource"}.get(t, "component")
            if t in COMPONENT_TYPES:
                out["type"] = str(item["fields"].get("type") or t)
            where = item["fields"].get("location") or item["fields"].get("path")
            if where:
                out["location"] = str(where)
            cells.append(finish(item, links(item, out)))
        elif t == "interface":
            interfaces.append(finish(item, common(item)))
        elif t == "slot":
            roles.append(finish(item, links(item, common(item))))
        elif t == "option":
            out = links(item, common(item))
            out.pop("lifecycle", None)
            fills = item["rel"].get("fills") or []
            rules = dict(raw.get(item["id"], {}).get("morphogen") or {})
            if fills and "fills" not in rules:
                rules["fills"] = [f"component:default/{name(s)}" for s in fills]
                if len(rules["fills"]) == 1:
                    rules["fills"] = rules["fills"][0]
            if rules:
                out["morphogen"] = rules
            if ev := evidence(item):
                out["evidence"] = ev
            options.append(out)
        else:
            left.append(f"{item['id']} ({t})")
            continue
        for r in raw.get(item["id"], {}).get("requirements") or []:
            if isinstance(r, dict):
                requirements.append({"about": [name(item["id"])], **r})

    head = {"apiVersion": API}
    if blueprint:
        for role in roles:      # a slot is a part open to choice among the catalog's options
            cell = {k: v for k, v in role.items() if k in ("name", "in", "owner", "description", "provides", "consumes",
                                                          "evidence")}
            cell["choose"] = {"role": role["name"], "from": [name(info.get("morphogen_from") or system)]}
            cells.append(cell)
        spec = {"cells": cells, "interfaces": interfaces, "requirements": requirements, "progress": {"method": "share"}}
        if info.get("morphogen_from"):
            spec = {"from": name(info["morphogen_from"]), **spec}
        docs = {"blueprint.yaml": head | {"kind": "Blueprint", "metadata": {"name": system, "system": system},
                                          "spec": spec}}
    else:
        if requirements:
            left.append(f"{len(requirements)} requirements (a map has none; mark the board as a blueprint)")
        docs = {"map.yaml": head | {"kind": "Map", "metadata": {"name": system},
                                    "spec": {"cells": cells, "interfaces": interfaces}}}
        if roles or options:
            docs["catalog.yaml"] = head | {"kind": "Catalog", "metadata": {"name": system, "system": system},
                                           "spec": {"roles": roles, "options": options}}
    docs = {"morphogen.yaml": head | {"kind": "Location", "metadata": {"name": f"{system}-files"},
                                      "spec": {"targets": sorted(docs)}}, **docs}
    return docs, left


def out_folder(folder):
    info = yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}
    where = Path(str(info.get("morphogen_out") or "graph/morphogen")).expanduser()
    return where if where.is_absolute() else Path(folder) / where


def main(folder):
    doc = yaml.safe_load(sys.stdin.read() or "") or {}
    docs, left = export(folder, doc)
    out = out_folder(folder)
    out.mkdir(parents=True, exist_ok=True)
    for file, d in docs.items():
        (out / file).write_text(yaml.safe_dump(d, sort_keys=False, allow_unicode=True, width=120))
    print(f"wrote {', '.join(docs)} to {out}")
    if left:
        print("left out: " + ", ".join(left))


if __name__ == "__main__":
    main(sys.argv[1])

"""The catalog of ontologies from graphboard's side (Substrate S-255): fetch the pinned files ontologies.yaml names,
check each digest, send them to Cognee (graphboard_cognee/ontologies.py builds the catalog dataset), and search it.

    graphboard.py ontologies load [--at FOLDER]                 fetch what is not cached, rebuild the catalog
    graphboard.py ontologies search QUERY [--kind class|property] [--in gist,schema] [--top N] [--at FOLDER]
    graphboard.py ontologies list [--at FOLDER]
    graphboard.py ontologies mappings TERM [--at FOLDER]       the mappings naming TERM (org:Organization)

FOLDER is any board folder (default .): its graphboard.yaml names the Cognee server, as for its boards. Files are
cached under $XDG_CACHE_HOME/graphboard/ontologies by digest; nothing is fetched that is already there."""
import hashlib
import os
import urllib.request
from pathlib import Path

import yaml

import storage

HERE = Path(__file__).resolve().parent
MANIFEST = HERE / "ontologies.yaml"


def manifest():
    return yaml.safe_load(MANIFEST.read_text())


def cache():
    return Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "graphboard" / "ontologies"


def fetched(entry):
    """The text of ENTRY's file: from the cache, or fetched from its pinned URL; refused if its digest differs."""
    where = cache() / entry["sha256"]
    if where.exists():
        data = where.read_bytes()
    else:
        request = urllib.request.Request(entry["url"], headers={"user-agent": "graphboard-ontologies"})
        with urllib.request.urlopen(request, timeout=120) as reply:
            data = reply.read()
    got = hashlib.sha256(data).hexdigest()
    if got != entry["sha256"]:
        raise ValueError(f"{entry['url']}: sha256 {got}, ontologies.yaml pins {entry['sha256']}")
    if not where.exists():
        where.parent.mkdir(parents=True, exist_ok=True)
        tmp = where.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.replace(where)
    return data.decode("utf-8")


def sources(found=None):
    """What the catalog is built from: each ontology, then each bridge, with its text."""
    found = found or manifest()
    out = []
    for role, group in (("ontology", "ontologies"), ("bridge", "bridges"), ("mappings", "mappings")):
        for prefix, entry in (found.get(group) or {}).items():
            text = (HERE / entry["file"]).read_text() if entry.get("file") else fetched(entry)
            out.append({"prefix": prefix, "namespace": entry.get("namespace", ""), "title": entry.get("title"),
                        "version": str(entry.get("version", "")), "url": entry.get("url") or entry.get("file"),
                        "license": entry.get("license"), "role": role,
                        "format": entry.get("format", "sssom" if role == "mappings" else "turtle"), "text": text})
    return out


def base(folder):
    return f"{storage.url(folder)}/graphboard/v1/ontologies"


def load(folder="."):
    return storage.send(base(folder), {"sources": sources()}, method="POST")


def search(query, kind=None, only=(), top=10, folder="."):
    return storage.send(f"{base(folder)}/search", {"query": query, "kind": kind, "ontologies": list(only), "top": top},
                        method="POST")


def mapped(term, folder="."):
    return storage.send(f"{base(folder)}/mappings", {"term": term}, method="POST") or []


def mappings(found):
    """Mappings as lines: confidence, subject, predicate, object, then the comment."""
    lines = []
    for c in found:
        sure = "  -  " if c["confidence"] is None else f"{c['confidence']:.2f}"
        lines.append(f"{sure}  {c['name']}  [{c['source']}]" + (f"  {c['comment']}" if c.get("comment") else ""))
    return "\n".join(lines)


def listed(folder="."):
    return storage.send(base(folder)) or []


def table(found):
    """The loaded ontologies, one line each: prefix, ontology or bridge, version, title."""
    return "\n".join(f"{o['prefix']:8} {o['role']:9} {o['version']:14} {o['title']}" for o in found)


def shown(terms):
    """Search results as lines: name, label, likeness, then the definition cut short."""
    lines = []
    for t in terms:
        extra = f"  parents {', '.join(t['parents'])}" if t.get("parents") else ""
        if t.get("kind") == "property" and (t.get("domain") or t.get("range")):
            extra += f"  {'|'.join(t.get('domain') or ['*'])} -> {'|'.join(t.get('range') or ['*'])}"
        lines.append(f"{t['likeness']:.2f}  {t['name']}  ({t['label']}){extra}")
        if t.get("definition"):
            lines.append(f"      {t['definition'][:160]}")
    return "\n".join(lines)

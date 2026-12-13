#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "rdflib==7.6.0",
#   # 2.10.0 drops JSON records whose keys differ from their siblings' (morph-kgc#393, fixed in #394, not released)
#   "morph-kgc @ git+https://github.com/morph-kgc/morph-kgc@85933595633297adb91c93761699b0f455291f4f",
# ]
# ///
"""A memory board's decisions from a decision record saved under FOLDER/material: a Markdown table with a row per
decision, | ID | text | status |, as in an append-only DECISIONS.md. Prints the board's RDF (N-Triples) for
graph.changes_from_rdf.

    decisions.py FOLDER

Each row is a decision named by its ID: its title (the row's first **bold** words), its text, its status (the last
cell, when it is one word), validFrom (the day in "Owner (YYYY-MM-DD)", else the first "(YYYY-MM-DD;" or "(YYYY-MM-DD)"), and the earlier decisions it names after
"supersedes" or "replaces" (supersedes), "amends", "corrects", "refines" or "extends" (revises), or "carries out"
(serves), each cited from its line. A decision superseded whole (its bare ID, not "S-12's wording") is valid through
the day the one superseding it was made, when that day is written. What becomes what is the mapping,
mappings/decisions.yarrrml.yaml, run by Morph-KGC."""
import json
import os
import re
import sys
import tempfile
from pathlib import Path

MAPPING = Path(__file__).resolve().parent.parent / "mappings" / "decisions.yarrrml.yaml"
ID = r"[A-Z][A-Za-z]*-\d+"
ROW = re.compile(rf"^\|\s*({ID})\s*\|(.*)\|\s*$")
VERBS = {"supersedes": "supersedes", "replaces": "supersedes", "amends": "revises", "corrects": "revises",
         "refines": "revises", "extends": "revises", "carries out": "serves"}
NAMED = re.compile(rf"\b({'|'.join(VERBS)})\b([^.;]*)", re.I)
WHOLE = re.compile(rf"({ID})(?!'s|\s*\()")       # the ID alone, not a part of it ("S-12's wording", "S-12 (b)")
DAY = re.compile(r"Owner \((\d{4}-\d{2}-\d{2})\)|\((\d{4}-\d{2}-\d{2})[;,)]")    # "Owner (day)", else "(day; ..."


def plain(text):
    return " ".join(text.replace("**", "").replace("`", "").split())


def records(folder):
    """Every decision row in the Markdown files under FOLDER/material, as the mapping's records."""
    folder = Path(folder)
    rows = {}
    for path in sorted((folder / "material").rglob("*.md")):
        where = path.relative_to(folder).as_posix()
        for n, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
            row = ROW.match(line)
            if not row or row[1] in rows:
                continue        # not a decision row, or its ID was used before: the first is kept
            cells = [c.strip() for c in row[2].split("|")]
            status = cells[-1].strip("* ").lower() if len(cells) > 1 and re.fullmatch(r"\**[A-Za-z]+\**", cells[-1]) else None
            text = " | ".join(cells[:-1] if status else cells)
            bold = re.search(r"\*\*(.+?)\*\*", text)
            cite = lambda words: f'stated | {where}:L{n} | "{words}"'
            one = {"slug": row[1], "title": plain(bold[1]).rstrip(".:") if bold else row[1],
                   "description": plain(text), "status": status, "evidence": [cite(f"| {row[1]} |")],
                   "supersedes": [], "revises": [], "serves": [], "whole": []}
            days = [d[0] or d[1] for d in DAY.findall(text)]
            if days:
                one["validFrom"] = next((d[0] for d in DAY.findall(text) if d[0]), days[0])
            for said in NAMED.finditer(text):
                relation, named = VERBS[said[1].lower()], re.findall(ID, said[2])
                for other in named:
                    if other != row[1] and other not in one[relation]:
                        one[relation].append(other)
                if named:
                    one["evidence"].append(cite(said[0].strip()))
                if relation == "supersedes":
                    one["whole"] += WHOLE.findall(said[2])
            rows[row[1]] = one
    for one in rows.values():
        for other in one.pop("whole"):
            if other in rows and one.get("validFrom"):
                ends = rows[other].get("validThrough")
                rows[other]["validThrough"] = min(ends, one["validFrom"]) if ends else one["validFrom"]
    for one in rows.values():   # a decision it names that the record does not have is left out
        for relation in ("supersedes", "revises", "serves"):
            one[relation] = [o for o in one[relation] if o in rows]
    return list(rows.values())


def rdf(folder):
    import morph_kgc
    with tempfile.TemporaryDirectory() as work:
        Path(work, "decisions.json").write_text(json.dumps(records(folder)))
        here = os.getcwd()
        os.chdir(work)      # the mapping's source is decisions.json, read from the working folder
        try:
            g = morph_kgc.materialize(f"[CONFIGURATION]\nlogging_level: WARNING\n[decisions]\nmappings: {MAPPING}\n")
        finally:
            os.chdir(here)
    return g.serialize(format="nt")


if __name__ == "__main__":
    sys.stdout.write(rdf(sys.argv[1]))

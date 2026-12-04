#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0", "mcp==2.3.0"]
# ///
"""An MCP server over one map folder, and the catalog beside it: any harness that speaks MCP can read, query and
change the map. Every change goes through the same checks as the command line.

    mcp_server.py FOLDER        (stdio)
"""

import functools
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

import graph
import mapkit


def changes_text(folder, changes, dry_run):
    done, new, data = mapkit.edit_map(folder, changes, dry_run)
    if new:
        return "\n".join(["nothing written; these changes would add problems:", *new])
    tail = "checked, nothing written (dry run)" if dry_run else f"written; the map now has {len(data['items'])} items"
    return "\n".join([*done, tail])


def told(run):
    """A refusal's reason reaches the model, not only that the tool failed."""
    @functools.wraps(run)
    def wrapped(*args, **kwargs):
        try:
            return run(*args, **kwargs)
        except (ValueError, OSError) as e:
            raise ToolError(mapkit.squash(e)) from e
    return wrapped


def server(folder):
    folder = Path(folder).resolve()
    if not (folder / "client.yaml").is_file():
        raise SystemExit(f"{folder} is not a map folder (no client.yaml)")
    mcp = MCPServer("mapkit")
    catalog = lambda: mapkit.shared_catalog(folder.parent)

    def inside(path):
        target = (folder / path).resolve()
        if not target.is_relative_to(folder) or not target.is_file():
            raise ValueError(f"no file {path!r} in this map folder")
        return target

    @mcp.tool()
    @told
    def overview() -> str:
        """The map at a glance: its ontology, items, open questions, problems and files. Start here."""
        data = mapkit.build(folder)
        style = data.get("style", {})
        files = [str(p.relative_to(folder)) for sub in ("material", "notes", "analysis")
                 for p in sorted((folder / sub).rglob("*")) if p.is_file()]
        out = [f"{data['title']} (pack {data.get('pack')}); web research {'on' if mapkit.web_allowed(folder) else 'off'}",
               "types: " + (", ".join(f"{n} = {s['term']}" for n, s in style.get("types", {}).items()) or "none"),
               "relations: " + (", ".join(f"{n} [{l[0]} / {l[1]}]" + (f" affects {data['affects'][n]}" if n in data.get("affects", {}) else "")
                                          for n, l in style.get("relations", {}).items()) or "none"),
               f"{len(data['items'])} items:", *["  " + graph.line(i) for i in data["items"][:150]]]
        for heading, rows in (("open questions", [q for _, q in data["questions"]]), ("problems", data["problems"]), ("files", files[:100])):
            if rows:
                out += [heading + ":", *["  " + r for r in rows]]
        return "\n".join(out)

    @mcp.tool()
    @told
    def search(words: str, linked_to: str = "") -> str:
        """Items in this map holding all the words (empty: all), optionally only those linked to one item."""
        return "\n".join(graph.line(i) for i in mapkit.find(folder, words, linked_to or None)) or "nothing"

    @mcp.tool()
    @told
    def context(item: str, hops: int = 1) -> str:
        """One item with its sources, what lies within `hops` links of it, and open questions about those."""
        return graph.context(folder, item, hops)

    @mcp.tool()
    @told
    def impact(item: str) -> str:
        """What is affected if this item changes, computed along relations that declare `affects`."""
        return graph.impact_text(folder, item)

    @mcp.tool()
    @told
    def query(sparql: str) -> str:
        """A SPARQL SELECT or ASK over this map. item:<name> is an item; mk:type its type; mk:<relation> a link;
        mk:<field> a field; rdfs:label its title."""
        return graph.query(folder, sparql)

    @mcp.tool()
    @told
    def read(path: str, start: int = 1, lines: int = 200) -> str:
        """A text file in this map folder, with line numbers, for quoting."""
        text = inside(path).read_text(errors="replace").splitlines()
        shown = [f"{n}: {l}" for n, l in enumerate(text[start - 1:start - 1 + lines], start)]
        return "\n".join(shown + ([f"({len(text)} lines in all)"] if len(text) > start - 1 + lines else []))

    @mcp.tool()
    @told
    def note(words: str, source: str = "the user") -> str:
        """Save what was said or pasted, as given, so the map can cite it. The words start on line 3."""
        return f"{mapkit.save_note(folder, words, source).relative_to(folder)} (the words start on line 3)"

    @mcp.tool()
    @told
    def fetch(url: str) -> str:
        """Save a public web page as text so it can be cited. Only where web research is on."""
        if not mapkit.web_allowed(folder):
            raise ValueError("web research is off for this map")
        return f"{mapkit.fetch(folder, url).relative_to(folder)} (the text starts on line 5)"

    @mcp.tool()
    @told
    def edit(changes: list[dict], dry_run: bool = False) -> str:
        """Change the map: all of the changes, or none if any adds a problem. Each is one of
        {set: name, type: t, title, description, <relation>: name or list, <field>: value, evidence: [..]}
        {drop: name}  {ask: question, about: name}  {answered: start of the question}
        {define_type: name, term, note}  {define_relation: name, labels: [from, to], affects: source|target, term}
        {drop_type: name}  {drop_relation: name}.
        Evidence: 'stated|inferred | <file>:L<n> | "<exact words>"', or 'recalled | model | <why you believe it>'."""
        return changes_text(folder, changes, dry_run)

    @mcp.tool()
    @told
    def catalog_find(words: str = "", linked_to: str = "") -> str:
        """Search the shared catalog: ontologies, places to search, options for slots. linked_to: what fills a slot,
        or is listed in a catalog."""
        found = mapkit.find(catalog(), words, linked_to or None)
        return "\n".join(graph.line(i) + "".join(f"\n    {k}: {v}" for k, v in i["fields"].items()) for i in found) or "nothing"

    @mcp.tool()
    @told
    def catalog_add(changes: list[dict], note_words: str = "", note_source: str = "", dry_run: bool = False) -> str:
        """Add to the shared catalog, which every map can read: only general, public facts about what options exist,
        never anything about the user or their material. Same changes as edit. note_words saves a source there first;
        cite it as notes/<the name returned>. Refused in a map that holds private material."""
        if not mapkit.web_allowed(folder):
            raise ValueError("this map holds private material (web research is off), so nothing goes from it to the shared catalog")
        target = catalog()
        if note_words and not changes:
            return f"{mapkit.save_note(target, note_words, note_source or 'research').relative_to(target)} (the words start on line 3)"
        return changes_text(target, changes, dry_run)

    return mcp


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    server(sys.argv[1]).run()

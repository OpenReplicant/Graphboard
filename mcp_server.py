#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0", "mcp==2.3.0"]
# ///
"""An MCP server over one board folder, and the catalog beside it: any harness that speaks MCP can read, query and
change the board. Every change goes through the same checks as the command line.

    mcp_server.py FOLDER                    (stdio)
    mcp_server.py FOLDER --http HOST:PORT   (Streamable HTTP at /mcp; a bare PORT binds 127.0.0.1;
                                             no authentication here: a reverse proxy in front owns it)
    ... --actor NAME                        who this server's callers are, in the board's ledger (default: agent).
                                             Fixed when it starts, in the MCP config the person writes; no tool call
                                             can name another.
"""

import contextlib
import functools
import inspect
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from mcp.server import MCPServer
from mcp.server.mcpserver import Context
from mcp.server.apps import Apps, ResourceCsp
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import ToolAnnotations

import approval
import graph
import graphboard
import ledger as ledgers
import modules
from board import Board


@contextlib.contextmanager
def refusing():
    """A refusal's reason reaches the model, not only that the tool failed."""
    try:
        yield
    except (ValueError, OSError) as e:
        raise ToolError(graphboard.squash(e)) from e


def told(run):
    if inspect.iscoroutinefunction(run):
        async def wrapped(*args, **kwargs):
            with refusing():
                return await run(*args, **kwargs)
    else:
        def wrapped(*args, **kwargs):
            with refusing():
                return run(*args, **kwargs)
    return functools.wraps(run)(wrapped)


VIEW = "ui://graphboard/board"


def server(folder, actor="agent"):
    folder = Path(folder).resolve()
    if not (folder / "client.yaml").is_file():
        raise SystemExit(f"{folder} is not a board folder (no client.yaml)")
    apps = Apps()
    here = Board(folder, actor)

    @apps.tool(resource_uri=VIEW, annotations={"readOnlyHint": True})
    @told
    def graph_view(limit: int = 300) -> str:
        """The board as a graph, for the board view: JSON {title, nodes: [{id, type, title, color}], edges: [{source,
        relation, target}], total, truncated}. At most `limit` items (the most linked first), up to 1000."""
        data, nodes, edges = graph.load(folder)
        limit = max(1, min(int(limit), 1000))
        degree = {}
        for e in edges:
            for end in (e["source"], e["target"]):
                degree[end] = degree.get(end, 0) + 1
        kept = sorted(nodes, key=lambda n: (-degree.get(n["id"], 0), n["id"]))[:limit]
        ids = {n["id"] for n in kept}
        colors = {k: v.get("color") for k, v in data.get("style", {}).get("types", {}).items()}
        out = []
        for n in kept:
            one = {"id": n["id"], "type": n["type"], "title": n["title"], "color": colors.get(n["type"])}
            if n["type"] == "hypothesis":
                one["hypothesis"] = {k: n["fields"].get(k) for k in ("status", "confidence", "date")}
            out.append(one)
        return json.dumps({"title": data["title"], "nodes": out, "total": len(nodes), "truncated": len(nodes) > len(kept),
                           "edges": [{k: e[k] for k in ("source", "relation", "target")} for e in edges
                                     if e["source"] in ids and e["target"] in ids][:5 * limit]}, ensure_ascii=False, default=str)

    apps.add_html_resource(VIEW, (Path(__file__).resolve().parent / "views" / "board.html").read_text(), name="board",
                           title="Graph", description="The board as a graph: items coloured by type, search, and each item's links and context.",
                           csp=ResourceCsp(connect_domains=[]))
    mcp = MCPServer("graphboard", extensions=[apps])
    catalog = lambda: graphboard.shared_catalog(folder.parent)

    def inside(path):
        target = (folder / path).resolve()
        if not target.is_relative_to(folder) or not target.is_file():
            raise ValueError(f"no file {path!r} in this board folder")
        return target

    offered = []                      # the board's modules whose tools are registered

    def offer():
        """Register the tools of modules the board has taken on and that are not offered yet. Returns those modules."""
        new = [m for m in here.items().get("modules", []) if m not in offered]
        offered.extend(new)
        for found in graphboard.hooks(new, "mcp_tools"):
            for run in found(folder):
                mcp.add_tool(told(run))
        return new

    async def taken_on(ctx):
        """After a call: if the board has just taken on a module, offer its tools and say how it works."""
        new = offer()
        if not new:
            return ""
        for tell in (ctx.session.send_tool_list_changed, ctx.notify_tools_changed):    # older and newer clients
            with contextlib.suppress(Exception):      # one that cannot be told sees the tools when it next connects
                await tell()
        return (f"\n\nThis board now uses the {', '.join(new)} module. Its tools may appear only from the next message.\n\n"
                + graphboard.guides(new))

    @mcp.tool()
    @told
    async def overview(ctx: Context) -> str:
        """The board at a glance: its ontology, items, open questions, problems and files. Start here."""
        data = here.items()
        style = data.get("style", {})
        files = [str(p.relative_to(folder)) for sub in ("material", "notes", "analysis")
                 for p in sorted((folder / sub).rglob("*")) if p.is_file()]
        out = [f"{data['title']} (pack {data.get('pack')}; ontologies {', '.join(data.get('ontologies', []))}); web research {'on' if graphboard.web_allowed(folder) else 'off'}",
               "types: " + (", ".join(f"{n} = {s['term'] or 'no term yet'}" + (f" ({s['match']})" if s.get('match') else "") for n, s in style.get("types", {}).items()) or "none"),
               "relations: " + (", ".join(f"{n} [{l[0]} / {l[1]}]" + (f" affects {data['affects'][n]}" if n in data.get("affects", {}) else "")
                                          for n, l in style.get("relations", {}).items()) or "none"),
               f"{len(data['items'])} items:", *["  " + graph.line(i) for i in data["items"][:150]]]
        for heading, rows in (("open questions", [q for _, q in data["questions"]]), ("problems", data["problems"]), ("files", files[:100])):
            if rows:
                out += [heading + ":", *["  " + r for r in rows]]
        return "\n".join(out) + await taken_on(ctx)

    @mcp.tool()
    @told
    def search(words: str, linked_to: str = "") -> str:
        """Items in this board holding all the words (empty: all), optionally only those linked to one item."""
        return "\n".join(graph.line(i) for i in here.find(words, linked_to or None)) or "nothing"

    @mcp.tool()
    @told
    def recall(message: str, said: list[str] | None = None, limit: int = 20) -> str:
        """The few items that bear on a message, best first, as JSON: {items: [{id, score, why, lines}], total,
        method, note}. said: earlier turns, oldest first. Then use context for one of them."""
        found = here.recall(message, said or [], limit)
        return json.dumps(found if found is not None else {"off": True}, ensure_ascii=False)

    @mcp.tool()
    @told
    def context(item: str, hops: int = 1) -> str:
        """One item with its sources, what lies within `hops` links of it, and open questions about those."""
        return here.context(item, hops)

    @mcp.tool()
    @told
    def impact(item: str) -> str:
        """What is affected if this item changes, computed along relations that declare `affects`."""
        return here.impact(item)

    @mcp.tool()
    @told
    def rollup(item: str, depth: int = 1) -> str:
        """A branch along partOf, summed up: what it holds, what crosses its edge, what is open. Start high, then
        open parts as needed."""
        return here.rollup(item, depth)

    @mcp.tool()
    @told
    def pack_tools() -> str:
        """The encoders, processors and decoders this board's pack offers."""
        return modules.listing(folder)

    @mcp.tool()
    @told
    def run_tool(name: str, dry_run: bool = False) -> str:
        """Run one of the pack's tools. Changes it makes go through the checks and the user's approval setting."""
        return modules.run(folder, name, dry_run, agent=actor)

    @mcp.tool()
    @told
    def query(sparql: str) -> str:
        """A SPARQL SELECT or ASK over this board. item:<name> is an item; custom:type its type; custom:<relation> a link;
        custom:<field> a field; rdfs:label its title."""
        return here.query(sparql)

    @mcp.tool()
    @told
    def answer(state: dict, questions: dict) -> str:
        """Typed questions answered from the board by its registered queries, as a decision response in JSON. Questions
        the board cannot answer are left out."""
        return json.dumps(here.answer({"state": state, "questions": questions}))

    @mcp.tool()
    @told
    def read(path: str, start: int = 1, lines: int = 200) -> str:
        """A text file in this board folder, with line numbers, for quoting."""
        text = inside(path).read_text(errors="replace").splitlines()
        shown = [f"{n}: {l}" for n, l in enumerate(text[start - 1:start - 1 + lines], start)]
        return "\n".join(shown + ([f"({len(text)} lines in all)"] if len(text) > start - 1 + lines else []))

    @mcp.tool()
    @told
    def note(words: str, source: str = "the user") -> str:
        """Save what was said or pasted, as given, so the board can cite it. The words start on line 3."""
        return f"{graphboard.save_note(folder, words, source).relative_to(folder)} (the words start on line 3)"

    @mcp.tool()
    @told
    def fetch(url: str) -> str:
        """Save a public web page as text so it can be cited. Only where web research is on."""
        if not graphboard.web_allowed(folder):
            raise ValueError("web research is off for this board")
        return f"{graphboard.fetch(folder, url).relative_to(folder)} (the text starts on line 5)"

    async def edit(changes: list[dict], ctx: Context, dry_run: bool = False, based_on: int | None = None) -> str:
        """Change the board. All changes are checked first: if any adds a problem, nothing happens. Then the user's
        approval setting decides which save now and which wait for them; the reply says which. Each is one of
        {set: name, type: t, title, description, <relation>: name or list, <field>: value, evidence: [..]}
        {drop: name}  {ask: question, about: name}  {answered: start of the question}
        {define_type: name, term, note}  {define_relation: name, labels: [from, to], affects: source|target, term}
        {drop_type: name}  {drop_relation: name}
        {rename: item, to: new-name, title}  {merge: duplicate, into: the one to keep}  {retype: item, type}
        {rename_type: t, to: new}  {rename_relation: r, to: new}  (the board's own words). Use these, never drop and
        add again: links, questions, evidence and history follow, and the old name is kept as an alias.
        Evidence: 'stated|inferred | <file>:L<n> | "<exact words>"', or 'recalled | model | <why you believe it>'.
        based_on: the ledger seq of the board you read (a change may carry its own based_on). A change that would
        replace a field changed after it is refused as stale, with the value now; the others still go."""
        return "\n".join(here.observe(changes, dry_run, based_on=based_on)) + await taken_on(ctx)

    offer()
    for more in graphboard.hooks(offered, "EDIT"):
        edit.__doc__ += "\n" + more
    mcp.add_tool(told(edit))

    @mcp.tool()
    @told
    def remember(name: str, type: str, evidence: str, title: str = "", part_of: str = "", needs: str = "",
                 property: str = "", value: str = "", link: str = "", to: str = "", instead: str = "") -> str:
        """Keep ONE thing in the board: call once for each. name: short-with-dashes. type: one word such as person,
        machine, place (made if new). evidence: copy one of the ready evidence lines whole. part_of / needs: the name
        of an item already remembered. link and to: any other link from THIS item to an item already remembered, e.g.
        link=ownedBy to=priya. instead: the item that link no longer goes to, when something changed (sold, moved);
        the old value is kept as history. A new part_of or property value replaces the old by itself. property and value: one detail about it. Use the types and link names your memory lists
        where they fit. The user's setting decides whether it saves now or waits for them."""
        return "\n".join(here.remember(name, type, evidence, title, part_of, needs, property, value, link, to, instead))

    @mcp.tool(annotations=ToolAnnotations(readOnlyHint=True))
    @told
    def ledger(since: int | None = None, limit: int = 50) -> str:
        """What has been done to this board, oldest first, one JSON line each: seq, at, op (observe, decide), agent,
        activity, cause, changes and more. since: only lines after that seq. At most `limit` (the latest), up to 500.
        Use the last seq as based_on when you change what you read."""
        found = ledgers.lines(folder, since)[-max(1, min(int(limit), 500)):]
        return "\n".join(json.dumps(ledgers.shown(r), ensure_ascii=False) for r in found) or "nothing yet"

    @mcp.tool()
    @told
    def window(message: str = "") -> str:
        """What you see on this board now, under your budget: goals, your tasks, pinned claims, then what bears on
        MESSAGE. Claims from untrusted sources come quoted. Records what you saw in the ledger (a see line)."""
        import window as windows
        return json.dumps(windows.window(folder, actor, message), ensure_ascii=False)

    @mcp.tool()
    @told
    def observe(message: str = "") -> str:
        """The board as an environment (Cascode's contract): text, fields, candidates, terminal. Records what you saw."""
        import boardenv
        return json.dumps(boardenv.observe(folder, actor, message), ensure_ascii=False)

    @mcp.tool()
    @told
    def execute(action: str, params: dict | None = None) -> str:
        """One action on the board as an environment: note {words} (write), ask {question} (read), or finish."""
        import boardenv
        return json.dumps(boardenv.execute(folder, actor, action, params or {}), ensure_ascii=False)

    @mcp.tool()
    @told
    def terms(meaning: str, kind: str = "class", top: int = 8) -> str:
        """Catalog terms nearest a meaning, from this board's ontologies: kind class (for a type) or property (for a
        relation). A word of the board takes one as its term (define_type / define_relation, term, match)."""
        import ontologies
        only = graphboard.build(folder).get("ontologies") or []
        return ontologies.shown(ontologies.search(meaning, kind if kind in ("class", "property") else None, only,
                                                  max(1, min(int(top), 30)), folder))

    @mcp.tool()
    @told
    def learn(dry_run: bool = False) -> str:
        """Ask the learner (Cascode's adopt-term skill) for a catalog term for each of this board's words that has
        none, and propose what it picks; the approval setting decides what saves. Off unless graphboard.yaml names
        the service. To pick one yourself: ontologies search, then define_type / define_relation with term."""
        import learner
        return "\n".join(learner.learn(folder, dry_run, actor))

    @mcp.tool()
    @told
    def catalog_find(words: str = "", linked_to: str = "") -> str:
        """Search the shared catalog: ontologies, places to search, options that exist. linked_to: only entries
        linked to that one."""
        found = Board(catalog()).find(words, linked_to or None)
        return "\n".join(graph.line(i) + "".join(f"\n    {k}: {v}" for k, v in i["fields"].items()) for i in found) or "nothing"

    @mcp.tool()
    @told
    def catalog_add(changes: list[dict], note_words: str = "", note_source: str = "", dry_run: bool = False) -> str:
        """Add to the shared catalog, which every board can read: only general, public facts about what options exist,
        never anything about the user or their material. Same changes as edit. note_words saves a source there first;
        cite it as notes/<the name returned>. Refused in a board that holds private material."""
        if not graphboard.web_allowed(folder):
            raise ValueError("this board holds private material (web research is off), so nothing goes from it to the shared catalog")
        target = catalog()
        if note_words and not changes:
            return f"{graphboard.save_note(target, note_words, note_source or 'research').relative_to(target)} (the words start on line 3)"
        return "\n".join(Board(target, actor).observe(changes, dry_run, to_catalog=True, setting=approval.mode(folder)))

    return mcp


def parse_args(argv):
    """[FOLDER] or [FOLDER, --http, HOST:PORT], either with --actor NAME after, to (folder, (host, port) or None, actor)."""
    argv, actor = list(argv), "agent"
    if "--actor" in argv:
        at = argv.index("--actor")
        if at + 1 >= len(argv) or not argv[at + 1].strip() or argv[at + 1].startswith("-"):
            raise SystemExit("--actor wants a name")
        actor = argv[at + 1]
        del argv[at:at + 2]
    return (*hosting(argv), actor)


def hosting(argv):
    if len(argv) == 3 and argv[1] == "--http":
        host, _, port = argv[2].rpartition(":")
        if not port.isdigit() or not 0 < int(port) < 65536:
            raise SystemExit(f"--http wants HOST:PORT or PORT, not {argv[2]!r}")
        return argv[0], (host or "127.0.0.1", int(port))
    if len(argv) != 1:
        raise SystemExit(__doc__)
    return argv[0], None


if __name__ == "__main__":
    folder, http, actor = parse_args(sys.argv[1:])
    if http:
        server(folder, actor).run("streamable-http", host=http[0], port=http[1])
    else:
        server(folder, actor).run()

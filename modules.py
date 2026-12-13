"""What a pack can do to a board, listed on its card:

    encoders:   {name: {run: scripts/x.py, does: "..."}}    input to graph: prints changes (JSON or YAML)
    processors: {name: {run: ..., does: ...}}               graph to graph or to an answer: prints changes or text
    decoders:   {name: {run: ..., does: ...}}               graph to some output: prints it

A tool is a script inside its pack's folder, run with the board folder as its only argument; a script that lists its
own dependencies (an inline `# /// script` block, PEP 723) runs through `uv run --script`, so a pack can use a
library graphboard does not carry. An encoder with  prints: rdf  prints RDF in the board's own form (N-Triples,
graph.changes_from_rdf) instead of changes: what a mapping file run by Morph-KGC writes. A processor that means to
change the board says  changes: true. All changes go through the board's checks and approval setting. A pack's code runs
with your permissions: only add packs you trust."""

import subprocess
import sys
from pathlib import Path

import yaml

ROLES = ("encoders", "processors", "decoders")


def tools(pack):
    """[(name, role, spec)] from a loaded pack."""
    return [(str(n), role, s or {}) for role in ROLES for n, s in (pack["card"].get(role) or {}).items()]


def listing(folder):
    import graphboard
    pack = graphboard.pack_of(folder)
    found = tools(pack)
    return "\n".join(f"  {n} ({role[:-1]}): {s.get('does', '')}" for n, role, s in found) or f"the {pack['name']} pack lists no tools"


def run(folder, name, dry_run=False, agent=None):
    """Run one of the pack's tools on FOLDER, with the board's YAML on its stdin. Returns text; changes it prints are
    submitted to the board, as AGENT's (who asked for the run), with the tool's name as the activity."""
    import approval
    import graphboard
    import storage
    pack = graphboard.pack_of(folder)
    hit = [(role, s) for n, role, s in tools(pack) if n == name]
    if not hit:
        raise ValueError(f"no tool called {name!r}:\n{listing(folder)}")
    role, spec = hit[0]
    script = (pack["folder"] / str(spec.get("run", ""))).resolve()
    if not script.is_relative_to(pack["folder"]) or not script.is_file():
        raise ValueError(f"{name}: its script is not in the pack")
    own = "# /// script" in script.read_text(errors="replace")[:2000]
    command = ["uv", "run", "--quiet", "--script"] if own else [sys.executable]
    try:
        done = subprocess.run([*command, str(script), str(Path(folder).resolve())], capture_output=True,
                              text=True, timeout=120, cwd=pack["folder"], input=storage.of(folder).read() or "")
    except subprocess.TimeoutExpired:
        raise ValueError(f"{name} took too long")
    except OSError as e:
        raise ValueError(f"{name} did not start ({command[0]}): {e}")
    if done.returncode:
        raise ValueError(f"{name} failed: {done.stderr.strip()[-400:]}")
    if role != "encoders" and not spec.get("changes"):
        return done.stdout
    try:
        if spec.get("prints") == "rdf":
            import graph
            changes = graph.changes_from_rdf(done.stdout, folder=folder)
        else:
            changes = yaml.safe_load(done.stdout) or []
    except Exception as e:      # YAML or RDF that does not parse
        raise ValueError(f"{name} did not print changes: {e}")
    return "\n".join(approval.submit(folder, changes, dry_run, agent=agent, activity=name))

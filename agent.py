"""Turn graphboard on as an agent: Claude Code with a long-term memory board and a board of its own code.

    memory   <clients>/memory            grows from what is said; saves go through the memory board's approval setting
    self     <clients>/self              rebuilt from the running code at each start
    work     <clients>/agent-workspace   a git worktree on the branch self/workspace (or self/workspace-… for a second
                                         agent folder), where it may change its code

Nothing here changes Claude Code's own settings: the servers, hooks and rules are passed to this one launch.
Changes it makes to its code take effect only when a person merges them."""

import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

import yaml

import approval
import local
import graphboard
import selfmap
from board import Board

BRANCH = "self/workspace"
SKILL = graphboard.HERE / "skills" / "agent" / "SKILL.md"
SECRET = re.compile(r"(sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY|"
                    r"\b(password|passwd|api[_ -]?key|secret|token)\b\s*[:=]\s*\S+)", re.I)


def memory(root):
    folder = Path(root) / "memory"
    if not (folder / "client.yaml").exists():     # the folder may be there already, holding skills or notes
        graphboard.new_client(root, "memory", pack="memory", into=True)
        info = yaml.safe_load((folder / "client.yaml").read_text())
        info.update({"web": False, "approve": "add"})
        (folder / "client.yaml").write_text(yaml.safe_dump(info, sort_keys=False))
    return folder.resolve()


def workspace(root, source=graphboard.HERE):
    path = (Path(root) / "agent-workspace").resolve()
    git = lambda *a, at=source: subprocess.run(["git", "-C", str(at), *a], capture_output=True, text=True)
    if git("status", "--porcelain").stdout.strip():
        raise ValueError(f"{source} has uncommitted changes: commit them first, so the agent's workspace holds the "
                         "code that is running")
    if not path.exists():
        git("worktree", "prune")                    # a workspace that was deleted no longer holds its branch
        branch = BRANCH
        if f"branch refs/heads/{BRANCH}\n" in git("worktree", "list", "--porcelain").stdout:
            branch = f"{BRANCH}-{hashlib.sha1(str(path).encode()).hexdigest()[:6]}"    # another folder's agent has it
        exists = git("rev-parse", "--verify", "--quiet", branch).returncode == 0
        made = git("worktree", "add", str(path), branch) if exists else git("worktree", "add", "-b", branch, str(path))
        if made.returncode:
            raise ValueError(f"could not make the workspace: {made.stderr.strip()}")
    head = git("rev-parse", "HEAD").stdout.strip()
    if git("merge-base", "--is-ancestor", head, "HEAD", at=path).returncode:
        # Bring an unchanged workspace up to the running code; leave one with its own work for the person to sort out.
        if git("status", "--porcelain", at=path).stdout.strip() or git("merge", "--ff-only", head, at=path).returncode:
            print(f"note: {path} does not hold the running code's latest commit", file=sys.stderr)
    return path


def extras(root):
    """What the operator adds in <root>/agent-servers.json: {"mcpServers": {name: {command, args, env}}, "allow": {name: [tools]},
    "plugins": [folders], "dirs": [folders], "tools": [permission rules]}.
    Each plugin folder is passed to Claude Code as --plugin-dir and each of dirs as --add-dir, for this launch only.
    Only the MCP tools listed under allow, and the rules under tools (Claude Code's, such as "Edit(/x/**)"), run without
    asking; the rest follow the manual permission mode. memory and self are reserved, as names and as folders: the boards
    change only through their servers, so a folder inside them cannot be added."""
    path = Path(root) / "agent-servers.json"
    if not path.exists():
        return {}, [], [], []
    data = json.loads(path.read_text())
    servers = data.get("mcpServers", {})
    if {"memory", "self"} & set(servers):
        raise ValueError(f"{path}: the names memory and self are reserved")
    dirs = [Path(d).expanduser().resolve() for d in data.get("dirs", [])]
    boards = [(Path(root) / name).resolve() for name in ("memory", "self")]
    if inside := [str(d) for d in dirs if any(d.is_relative_to(b) for b in boards)]:
        raise ValueError(f"{path}: dirs inside the memory or self board cannot be added: {', '.join(inside)}")
    allow = [f"mcp__{name}__{tool}" for name, tools in data.get("allow", {}).items() if name in servers for tool in tools]
    allow += [str(rule) for rule in data.get("tools", [])]
    return servers, allow, [str(Path(p).expanduser()) for p in data.get("plugins", [])], [str(d) for d in dirs]


def branch_of(work):
    return subprocess.run(["git", "-C", str(work), "branch", "--show-current"], capture_output=True, text=True).stdout.strip() or BRANCH


def command(root, claude, model=None):
    """(arguments, folder to start in). Sets up the three folders."""
    root = Path(root).expanduser().resolve()
    root.mkdir(parents=True, exist_ok=True)
    remembers, own, work = memory(root), root / "self", workspace(root)
    selfmap.refresh(own)
    graphboard.shared_catalog(root)
    servers = {name: graphboard.mcp_config(folder)["mcpServers"]["graphboard"] for name, folder in (("memory", remembers), ("self", own))}
    added, allowed, plugins, dirs = extras(root)
    servers.update(added)
    run = f"UV_OFFLINE=1 {shlex.quote(str(graphboard.HERE / 'graphboard.py'))} hook"
    hook = lambda what: [{"hooks": [{"type": "command", "command": f"{run} {what} {shlex.quote(str(remembers))}"}]}]
    # The boards are changed through their servers, which apply the approval setting; never by writing the files.
    guarded = [remembers, own.resolve(), (root / "catalog").resolve(), work / ".claude", graphboard.HERE]
    settings = {"hooks": {"SessionStart": hook("session"), "UserPromptSubmit": hook("prompt")},
                "permissions": {"deny": [*[f"Edit(/{folder}/**)" for folder in guarded],
                                         *[f"Edit(/{root / name})" for name in ("graphboard.yaml", "same-lines.yaml")]]}}
    about = (SKILL.read_text() + f"\n\nYour running code: {graphboard.HERE} (read only). Your workspace: {work} (branch {branch_of(work)}). "
             f"The memory board: {remembers}. The self board: {own.resolve()}.")
    args = [claude, "--permission-mode", "manual", "--setting-sources", "project", "--strict-mcp-config",
            "--mcp-config", json.dumps({"mcpServers": servers}), "--settings", json.dumps(settings),
            "--append-system-prompt", about, "--add-dir", str(graphboard.HERE), *[a for d in dirs for a in ("--add-dir", d)],
            *(["--model", model] if model else []), *[a for p in plugins for a in ("--plugin-dir", p)], "--allowedTools", "mcp__memory", "mcp__self", *allowed]
    return args, work


def start(root, model=None):
    claude = shutil.which("claude")
    if not claude:
        raise ValueError("the claude command is not installed or not on the PATH")
    cfg = local.config(Path(root).expanduser())
    args, work = command(root, claude, str(cfg["name"]) if cfg else model)
    print(f"memory and self boards in {Path(root).expanduser()}; workspace {work}", file=sys.stderr)
    os.chdir(work)
    os.execve(claude, args, local.environment(Path(root).expanduser(), cfg) if cfg else dict(os.environ))


def at_start(folder):
    """The SessionStart hook: what is in memory, briefly. Claude Code adds what this prints to the session."""
    data = Board(folder).items()
    waiting = len(Board(folder).waiting())
    out = [f"Long-term memory: {len(data['items'])} items; approve: {Board(folder).mode()}; {waiting} changes waiting for the user.",
           "Use the memory tools (context, search, query) for detail. Items, newest last:"]
    out += [f"  {i['id']} ({i['type']}): {i['title']}" for i in data["items"]]
    if data["questions"]:
        out += ["Open questions:"] + [f"  {q}" for _, q in data["questions"]]
    text = "\n".join(out)
    return text if len(text) < 9000 else text[:2500] + "\n  ...\n" + text[-6000:]


def at_prompt(folder, event):
    """The UserPromptSubmit hook: keep the user's words so memory can cite them."""
    said = str(event.get("prompt") or "").strip()
    if not said or said.startswith("/"):
        return ""
    if said.lower().startswith("off the record") or SECRET.search(said):
        return "These words were not saved to memory (off the record, or they look like they hold a secret). Do not map them."
    note = graphboard.save_note(folder, said, "the user, in a session").relative_to(folder)
    return (f"The user's words are saved in the memory board at {note} (they start on line 3). If anything in them is worth "
            "knowing again, add it with the memory edit tool, citing that note.")

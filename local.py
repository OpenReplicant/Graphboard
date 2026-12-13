"""An instance on a local model: a folder of boards with a graphboard.yaml saying which model answers.

    model:
      gateway: http://127.0.0.1:8080/anthropic   anything that speaks Anthropic's Messages API (here, Bifrost)
      name: lmstudio/k2-horizon-3.7b             as the gateway names it
      token_env: GRAPHBOARD_GATEWAY_KEY              optional: the variable holding the gateway's key
      small: nim/thinkingmachines/inkling-2-mini  optional: the model Claude Code uses for its small, background work
                                                   (titles, summaries, the "haiku" slot); the rest uses `name`
      max_output: 4096

Claude Code is run with its own config folder (ROOT/.claude-home) and the gateway's key, so it holds no claude.ai
login to send anywhere, and none of your settings, memory or plugins: it starts blank."""

import json
import os
import re
from pathlib import Path

import yaml

import approval
import graphboard
from board import Board

CONFIG = "graphboard.yaml"
SKILL = graphboard.HERE / "skills" / "local" / "SKILL.md"
PLACEHOLDER = "graphboard-local"                 # a key that is nobody's: without one, a saved login would be sent
# Variables that could point Claude Code somewhere else or hand it a credential.
FOREIGN = re.compile(r"^(ANTHROPIC_|CLAUDE|AWS_BEARER|CLOUD_ML|VERTEX_)")
# Tools left out for a small model: each costs room in its context.
# Also `overview` and `recall` (memory comes with each message) and `note` (their words are saved already).
SPARE = ("query", "fetch", "catalog_add", "catalog_find", "run_tool", "pack_tools", "overview", "note", "edit", "recall")
CALLS = 10                                   # tool calls for one message before it is stopped
TURNS = 6                                    # recent messages and replies sent along
SMALL = 60                                   # items a board may hold and still be sent whole


def config(root):
    """The model settings for the instance at ROOT, or None for an ordinary folder of boards."""
    try:
        found = (yaml.safe_load((Path(root) / CONFIG).read_text()) or {}).get("model")
    except FileNotFoundError:
        return None
    except (OSError, yaml.YAMLError, AttributeError) as error:
        raise ValueError(f"{Path(root) / CONFIG}: {error}")
    if found is None:               # a graphboard.yaml that only turns a module on
        return None
    gate = found.get("gateway") if isinstance(found, dict) else None
    if not isinstance(found, dict) or not found.get("name") or (gate and not str(gate).startswith(("http://", "https://"))) \
            or (not gate and not str(found["name"]).startswith("claude-")):
        raise ValueError(f"{Path(root) / CONFIG}: model needs a name, and a gateway address unless it is a claude- model")
    return found


def token(cfg):
    name = cfg.get("token_env")
    if not name:
        return PLACEHOLDER
    if not os.environ.get(name):
        raise ValueError(f"set {name} to the gateway's key first")
    return os.environ[name]


def environment(root, cfg, base=None):
    if not cfg.get("gateway"):   # a Claude model on your own login: only drop what a surrounding session set
        source = os.environ if base is None else base
        return {**{k: v for k, v in source.items() if not k.startswith(("CLAUDECODE", "CLAUDE_CODE_"))}, "GRAPHBOARD_NO_WEB": "1"}
    env = {k: v for k, v in (os.environ if base is None else base).items() if not FOREIGN.match(k)}
    name = str(cfg["name"])
    env.update({"CLAUDE_CONFIG_DIR": str(Path(root).resolve() / ".claude-home"), "ANTHROPIC_BASE_URL": str(cfg["gateway"]),
                "ANTHROPIC_AUTH_TOKEN": token(cfg), "ANTHROPIC_MODEL": name,
                **{f"ANTHROPIC_DEFAULT_{size}_MODEL": (str(cfg["small"]) if size == "HAIKU" and cfg.get("small") else name)
                   for size in ("HAIKU", "SONNET", "OPUS")},
                "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": str(cfg.get("max_output", 4096)),
                "GRAPHBOARD_NO_WEB": "1"})
    return env


def shown(item):
    """One item as the memory lists it."""
    links = "; ".join(f"{rel} {', '.join(to)}" for rel, to in item["rel"].items())
    facts = "; ".join(f"{k}: {str(v)[:60]}" for k, v in list((item.get("fields") or {}).items())[:6])
    past = "; ".join(f"{w['property']} was {w['value'][:40]} until {w['until']}" for w in (item.get("was") or [])[-2:])
    return (f"- {item['id']} ({item['type']}) {item['title']}" + (f" {{{facts}}}" if facts else "")
            + (f" [{links}]" if links else "") + (f" (before: {past})" if past else ""))


def listed(folder, data, message, said):
    """The memory's lines about items: all of a small board; of a larger one, those recall picks for MESSAGE."""
    items = data["items"]
    count = f"Items on the board ({len(items)})"
    found = Board(folder).recall(message, [e["text"] for e in said], data=data) if len(items) > SMALL else None
    if found is None:                                     # small, or recall is off
        return [count + ":", *[shown(i) for i in items[:SMALL]], *(["- ... more: use `search`"] if len(items) > SMALL else [])]
    by = {i["id"]: i for i in items}
    out = [f"{count}. Listed here: only those that seem to bear on this message; use `search` for others:"]
    for entry in found["items"]:
        out.append(shown(by[entry["id"]]) + "".join(f' (written: "{l}")' for l in entry.get("lines", [])))
    if not found["items"]:
        out.append("- (none stood out)")
    return out + ([f"({found['note']})"] if found.get("note") else [])


def memory(folder, entries=(), message=""):
    """What the model starts each message knowing: the map (or what of it bears on MESSAGE), what waits, and the latest
    turns. It is put together here, so nothing depends on the model remembering to look, and the conversation never
    outgrows a small context."""
    data = Board(folder).items()
    types, links, _ = graphboard.everyday(data)
    said = [e for e in entries if e["who"] in ("you", "claude")][-TURNS:]
    out = ["Types in this board: " + ("; ".join(f"{n} ({m[:60]})" if m else n for n, m in types.items()) or "none yet"),
           "Link names in this board: " + ", ".join(links),
           *listed(folder, data, message, said)]
    waiting = Board(folder).waiting()
    if waiting:
        out.append("Waiting for the user's approval (not in the board yet, do not send again):")
        out += [f"- {approval.describe(e['change'])[:160]}" for e in waiting[-20:]]
    if said:
        out.append("Latest conversation:")
        out += [f"- {'them' if e['who'] == 'you' else 'you'}: {graphboard.squash(e['text'])[:300]}" for e in said]
    return "\n".join(out)


def prompt(folder, message, note, entries=()):
    """The message as sent: their words, what is remembered, and an evidence line ready to copy for each line."""
    lines = (Path(folder) / note).read_text(errors="replace").splitlines()
    ready = [f'stated | {note}:L{n} | "{graphboard.squash(line)}"' for n, line in enumerate(lines, 1) if n > 2 and line.strip()]
    return (f"{message}\n\n[Memory, for reference:\n{memory(folder, entries, message)}]\n\n"
            "[Their words above are saved. Evidence lines you can copy exactly:\n" + "\n".join(ready[:12]) + "]")


def chat_command(folder, claude, message, cfg):
    """Like chat.command, for a local model: a short system prompt of our own, the board's server and nothing else."""
    return [claude, "-p", message, "--model", str(cfg["name"]), "--output-format", "stream-json", "--verbose",
            "--tools", "", "--strict-mcp-config", "--setting-sources", "project", "--disable-slash-commands",
            "--mcp-config", json.dumps(graphboard.mcp_config(folder)), "--allowedTools", "mcp__graphboard",
            "--disallowedTools", *[f"mcp__graphboard__{tool}" for tool in SPARE], "--system-prompt", SKILL.read_text(),
            *([] if cfg.get("gateway") else ["--no-session-persistence"])]

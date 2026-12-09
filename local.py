"""An instance on a local model: a folder of boards with a graphboard.yaml saying which model answers.

    model:
      gateway: http://127.0.0.1:8080/anthropic   anything that speaks Anthropic's Messages API (here, Bifrost)
      name: lmstudio/k2-horizon-3.7b             as the gateway names it
      upstream: http://127.0.0.1:1234            optional: where the gateway made by `gateway` sends requests
      token_env: GRAPHBOARD_GATEWAY_KEY              optional: the variable holding the gateway's key
      small: nim/thinkingmachines/inkling-2-mini  optional: the model Claude Code uses for its small, background work
                                                   (titles, summaries, the "haiku" slot); the rest uses `name`
      max_output: 4096

Claude Code is run with its own config folder (ROOT/.claude-home) and the gateway's key, so it holds no claude.ai
login to send anywhere, and none of your settings, memory or plugins: it starts blank."""

import json
import os
import re
import shutil
import subprocess
import urllib.error
import urllib.request
from pathlib import Path

import yaml

import approval
import graphboard
import providers
import recall
from board import Board

CONFIG = "graphboard.yaml"
SKILL = graphboard.HERE / "skills" / "local" / "SKILL.md"
GATEWAY = "http://127.0.0.1:8080/anthropic"
UPSTREAM = "http://127.0.0.1:1234"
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


def create(root, name, gateway=GATEWAY, upstream=UPSTREAM, token_env=None):
    """A new instance: its settings, one blank board, and the gateway's configuration."""
    root = Path(root).expanduser().resolve()
    if (root / CONFIG).exists():
        raise ValueError(f"{root / CONFIG} is already there")
    root.mkdir(parents=True, exist_ok=True)
    model = {"gateway": gateway, "name": name, "upstream": upstream, **({"token_env": token_env} if token_env else {}), "max_output": 4096}
    (root / CONFIG).write_text(yaml.safe_dump({"model": model}, sort_keys=False))
    folder = graphboard.new_client(root, "mind", pack=graphboard.GENERAL)
    info = yaml.safe_load((folder / "client.yaml").read_text()) or {}
    info["web"] = False                          # web search is Anthropic's; a local model has none
    (folder / "client.yaml").write_text(yaml.safe_dump(info, sort_keys=False, allow_unicode=True))
    provider = name.split("/")[0] if "/" in name else "local"
    gateway_dir = root / ".gateway"
    gateway_dir.mkdir(exist_ok=True)
    (gateway_dir / "config.json").write_text(json.dumps({
        "$schema": "https://www.getbifrost.ai/schema",
        "providers": {provider: {"keys": [{"name": f"{provider}-key", "value": "not-needed", "models": ["*"], "weight": 1.0}],
                                 "network_config": {"base_url": upstream, "allow_private_network": True,
                                                    "default_request_timeout_in_seconds": 600},
                                 "custom_provider_config": {"base_provider_type": "openai"}}},
        "client": {"enforce_auth_on_inference": False}}, indent=1))
    gateway_dir.chmod(0o777)                      # the container writes its database here
    (gateway_dir / "config.json").chmod(0o666)
    return folder


def container(root):
    return "graphboard-gateway-" + graphboard.slugify(Path(root).resolve().name)


def gateway(root, down=False, run=subprocess.run, have=None):
    """Start (or stop) Bifrost for this instance: only on this machine, from an image already here."""
    root = Path(root).expanduser().resolve()
    cfg, docker = config(root), shutil.which("docker")
    if not cfg or not cfg.get("gateway") or not docker:
        raise ValueError("needs an instance (graphboard.py instance) and docker")
    if down:
        done = run([docker, "stop", container(root)], capture_output=True, text=True)
    else:
        port = re.search(r":(\d+)", cfg["gateway"].split("//", 1)[1])
        try:
            wanted = providers.named((root / ".gateway" / "config.json").read_text())
        except FileNotFoundError:
            wanted = []
        have = {n: v for n, v in (providers.keys() if have is None else have).items() if n in wanted}
        # "-e NAME" with no value: docker takes it from our environment, so no key appears on a command line
        done = run([docker, "run", "-d", "--rm", "--name", container(root), "--pull", "never", "--network", "host",
                    "-e", "APP_HOST=127.0.0.1", "-e", f"APP_PORT={port[1] if port else 8080}",
                    *[x for n in have for x in ("-e", n)], "-v", f"{root / '.gateway'}:/app/data", "maximhq/bifrost:latest"],
                   capture_output=True, text=True, **({"env": {**os.environ, **have}} if have else {}))
    if done.returncode:
        raise ValueError(done.stderr.strip() or "docker failed")
    return f"gateway {'stopped' if down else 'started'}: {container(root)}"


def check(root, send=None):
    """One small request through the gateway, asking the model to call a tool. Returns what happened."""
    root = Path(root).expanduser().resolve()
    cfg = config(root)
    if not cfg:
        raise ValueError(f"{root} is not an instance: no {CONFIG}")
    if not cfg.get("gateway"):
        return f"{cfg['name']} runs on your Claude login; there is no gateway to check"
    body = {"model": cfg["name"], "max_tokens": 600, "stream": False,
            "messages": [{"role": "user", "content": "Save a note that says: hello. Use the tool."}],
            "tools": [{"name": "note", "description": "Save text as a note",
                       "input_schema": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]}}]}

    def post():
        request = urllib.request.Request(str(cfg["gateway"]).rstrip("/") + "/v1/messages", json.dumps(body).encode(),
                                         {"Content-Type": "application/json", "anthropic-version": "2023-06-01",
                                          "Authorization": f"Bearer {token(cfg)}"})
        with urllib.request.urlopen(request, timeout=600) as response:
            return json.load(response)

    try:
        answer = (send or post)()
    except urllib.error.HTTPError as error:
        raise ValueError(f"the gateway refused ({error.code}): {error.read().decode(errors='replace')[:300]}")
    except (urllib.error.URLError, OSError, json.JSONDecodeError) as error:
        raise ValueError(f"no answer from {cfg['gateway']}: {error}. Is the gateway up (graphboard.py gateway {root})?")
    called = [b for b in answer.get("content", []) if b.get("type") == "tool_use"]
    if not called:
        raise ValueError(f"{cfg['name']} answered but did not call the tool; graphboard needs a model that can")
    return f"{cfg['name']} answers through {cfg['gateway']} and can call tools"

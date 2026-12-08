#!/usr/bin/env python3
"""Other people's models through an instance's one gateway, so tests do not use the Claude login.

    ./providers.py ~/mind       add a provider for each key that is there to that instance's Bifrost, and restart it
    bench/run.py openrouter/nvidia/nemotron-3.5-super-vl:free --gateway http://127.0.0.1:8080/anthropic

Keys are taken from the environment, or from the repository's .env (never committed): only the names below. The
gateway's settings name the variables and hold no key; `graphboard.py gateway` hands them to the container by name. Free
models may keep what is sent to them: run them on made-up cases, never on a real board. A model is only reached through
them when it is named with their prefix."""

import argparse
import json
import os
import re
import sys
import time
from pathlib import Path

KEYS = {"openrouter": "OPENROUTER_API_KEY", "gemini": "GEMINI_API_KEY", "groq": "GROQ_API_KEY",
        "mistral": "MISTRAL_API_KEY"}
ENV = Path(__file__).resolve().parent / ".env"


def keys(path=ENV, environ=os.environ):
    """variable -> key, for the providers' variables and no others."""
    found = {}
    try:
        for line in Path(path).read_text().splitlines():
            name, eq, value = line.strip().removeprefix("export ").partition("=")
            if eq and name.strip() in KEYS.values() and value.strip().strip("\"'"):
                found[name.strip()] = value.strip().strip("\"'")
    except FileNotFoundError:
        pass
    found.update({n: environ[n] for n in KEYS.values() if environ.get(n)})
    return found


def named(config):
    """The provider variables CONFIG (a gateway's settings, as text) refers to. Never any other variable."""
    return [n for n in KEYS.values() if re.search(rf'"env\.{n}"', config)]


def add(config, have):
    """Add to CONFIG (the settings' path) a provider for each key in HAVE, leaving those already there alone.
    Returns the names added."""
    doc = json.loads(Path(config).read_text())
    new = [p for p, n in KEYS.items() if n in have and p not in doc["providers"]]
    for p in new:
        doc["providers"][p] = {"keys": [{"name": f"{p}-key", "value": f"env.{KEYS[p]}", "models": ["*"], "weight": 1.0}],
                               "network_config": {"default_request_timeout_in_seconds": 300}}
    if new:
        Path(config).write_text(json.dumps(doc, indent=1))
    return new


def main(argv=None):
    import local
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("root", type=Path)
    args = parser.parse_args(argv)
    root = args.root.expanduser().resolve()
    try:
        new = add(root / ".gateway" / "config.json", keys())
        print("added: " + (", ".join(new) or "nothing new"))
        try:
            print(local.gateway(root, down=True))
        except ValueError:
            pass                                    # it was not running
        for attempt in range(20):
            try:
                print(local.gateway(root))
                return 0
            except ValueError as error:             # the old container takes a moment to be gone
                if "already in use" not in str(error) or attempt == 19:
                    raise
                time.sleep(0.5)
    except (ValueError, OSError, KeyError) as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

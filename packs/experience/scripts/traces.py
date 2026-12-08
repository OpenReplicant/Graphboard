#!/usr/bin/env python3
"""Episode files from dual-process harness traces saved under FOLDER/material/traces. Each executed step becomes a
line with the structured observation before and after; the last step of an episode has no observation after it and is
left out. Only what the agent saw is read: nothing from an evaluator. Prints changes: the world and its actions."""
import json
import sys
from pathlib import Path

import episodes

IGNORE = {"summary", "steps_used", "step_budget", "mission"}


def main(folder):
    folder = Path(folder)
    out = folder / "material" / "episodes"
    out.mkdir(parents=True, exist_ok=True)
    how = {**episodes.settings(folder)}
    how["ignore"] = sorted(IGNORE | set(how.get("ignore", [])))
    actions = {}
    traces = {p: json.loads(p.read_text()).get("steps", []) for p in sorted((folder / "material" / "traces").glob("*.json"))}
    how["things"] = set().union(set(), *[episodes.listed_things(s["state"]["observation"]) for steps in traces.values() for s in steps])
    for path, steps in traces.items():
        lines = []
        for now, then in zip(steps, steps[1:]):
            if now.get("verdict") != "run":
                continue
            before, after = (episodes.flatten(s["state"]["observation"], how) for s in (now, then))
            action = now["action"]
            lines.append(json.dumps({"episode": path.stem, "step": now["index"], "action": action,
                                     "params": now.get("params") or {}, "before": before, "after": after}))
        if lines:
            (out / f"{path.stem}.jsonl").write_text("\n".join(lines) + "\n")
    for name, steps in episodes.load(folder).items():
        for step in steps:
            actions.setdefault(step["action"], step["at"])
    if not actions:
        raise SystemExit("no traces in material/traces and no episodes in material/episodes")
    name = folder.resolve().name
    changes = [{"set": "world", "type": "world", "title": f"World seen in {name}",
                "evidence": [episodes.evidence(next(iter(actions.values())), "stated")]}]
    changes += [{"set": f"act-{a}".replace("_", "-"), "type": "action", "title": a, "partOf": "world",
                 "evidence": [episodes.evidence(at, "stated")]} for a, at in sorted(actions.items())]
    current = existing(folder)
    print(json.dumps([c for c in changes if c["set"] not in current]))


def existing(folder):
    import yaml
    path = folder / "board.yaml"
    if not path.is_file():
        path = folder / "map.yaml"                  # made before the rename
    doc = (yaml.safe_load(path.read_text()) if path.is_file() else None) or {}
    return {n: f for group in (doc.get("items") or {}).values() for n, f in (group or {}).items()}


if __name__ == "__main__":
    main(sys.argv[1])

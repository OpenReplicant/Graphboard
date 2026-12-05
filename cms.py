"""What the content screen reads and does for one map. The person at the screen is the owner of the map: what they do
here saves directly (agents' changes wait as the approval setting says)."""

import json
from pathlib import Path

import yaml

import approval
import graph
import local
import mapkit
import modules
import reshape

HIDDEN = ("graph",)


def card(folder):
    try:
        info = yaml.safe_load((Path(folder) / "client.yaml").read_text())
        return info if isinstance(info, dict) else {}
    except (OSError, yaml.YAMLError):
        return {}


def files(folder):
    out = []
    for p in sorted(Path(folder).rglob("*")):
        rel = p.relative_to(folder)
        if p.is_file() and rel.parts[0] not in HIDDEN and not any(x.startswith(".") for x in rel.parts) and p.name != "map.html":
            out.append(rel.as_posix())
    return out


def data(folder):
    folder = Path(folder).resolve()
    built, info, pack = mapkit.build(folder), card(folder), mapkit.pack_of(folder)
    try:
        lines = (folder / ".mapkit" / "log.jsonl").read_text().splitlines()[-30:]
    except FileNotFoundError:
        lines = []
    recent = [{"at": r["at"], "action": r["action"],
               "what": approval.describe(r["change"]) if "change" in r else "; ".join(r.get("done", []))}
              for r in (json.loads(l) for l in reversed(lines))]
    waiting = [{"id": w["id"], "why": w.get("why") or approval.WHY[w["kind"]], "what": approval.describe(w["change"]),
                "same_as": (w.get("same") or {}).get("item"),
                "evidence": mapkit.many(w["change"].get("evidence")) + mapkit.many(w["change"].get("add_evidence"))}
               for w in approval.queue(folder)]
    seen = {**built, "name": str(info.get("name") or folder.name), "pack_name": pack["name"],
            "types": built["style"]["types"], "relations": built["style"]["relations"], "files": files(folder), "waiting": waiting, "recent": recent,
            "model": (local.config(folder.parent) or {}).get("name"), "mode": approval.mode(folder), "web": {True: "on", False: "off"}.get(info.get("web"), "automatic"),
            "web_now": mapkit.web_allowed(folder),
            "tools": [{"name": n, "role": role[:-1], "does": s.get("does", "")} for n, role, s in modules.tools(pack)]}
    for run in mapkit.hooks(built["modules"], "screen"):
        seen.update(run(folder, built))
    return seen


def act(folder, body):
    folder, do = Path(folder).resolve(), body.get("do")
    if do in reshape.SCREEN:
        return reshape.from_screen(folder, body)
    if do in ("approve", "reject"):
        approval.decide(folder, str(body.get("id")), do == "approve", who="content view")
    elif do == "same":
        return approval.same_as(folder, str(body.get("id")), who="content view")
    elif do == "undo":
        approval.undo(folder)
    elif do in ("mode", "web"):
        info, to = card(folder), body.get("to")
        if do == "mode" and to in approval.MODES:
            info["approve"] = to
        elif do == "web" and to in ("automatic", "on", "off"):
            info.pop("web", None)
            if to != "automatic":
                info["web"] = to == "on"
        else:
            raise ValueError("not a setting")
        (folder / "client.yaml").write_text(yaml.safe_dump(info, sort_keys=False, allow_unicode=True))
    elif do == "run":
        return modules.run(folder, str(body.get("tool")))
    else:
        offered = {k: v for found in mapkit.hooks(mapkit.build(folder).get("modules", []), "ACTIONS") for k, v in found.items()}
        if do not in offered:
            raise ValueError("not an action")
        offered[do](folder, body)
    return "ok"


def about(folder, name):
    """What the item page needs beyond the map: what a change to it affects."""
    found, _ = graph.impact(folder, name)
    return [{"id": node["id"], "via": path} for node, _, path in found]

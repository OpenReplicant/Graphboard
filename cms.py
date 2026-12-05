"""What the content screen reads and does for one map. The person at the screen is the owner of the map: what they do
here saves directly (agents' changes wait as the approval setting says)."""

import json
from pathlib import Path

import yaml

import approval
import compat
import graph
import local
import mapkit
import modules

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
    items = {i["id"]: i for i in built["items"]}
    slots = {}
    for slot in built["items"]:
        if slot["type"] != "slot":
            continue
        found = []
        for option in built["items"]:
            if slot["id"] in option["rel"].get("fills", []):
                f, u, unsourced = compat.judge(option, slot, items) if slot["requires"] else ([], [], [])
                found.append({"id": option["id"], "verdict": compat.verdict(f, u) if slot["requires"] else "unjudged",
                              "failures": f, "unknowns": u, "unsourced": unsourced})
        slots[slot["id"]] = found
    words = mapkit.map_vocabulary(pack, approval.document(folder), [])
    try:
        lines = (folder / ".mapkit" / "log.jsonl").read_text().splitlines()[-30:]
    except FileNotFoundError:
        lines = []
    recent = [{"at": r["at"], "action": r["action"],
               "what": approval.describe(r["change"]) if "change" in r else "; ".join(r.get("done", []))}
              for r in (json.loads(l) for l in reversed(lines))]
    waiting = [{"id": w["id"], "why": w.get("why") or approval.WHY[w["kind"]], "what": approval.describe(w["change"]),
                "evidence": mapkit.many(w["change"].get("evidence")) + mapkit.many(w["change"].get("add_evidence"))}
               for w in approval.queue(folder)]
    return {**built, "name": str(info.get("name") or folder.name), "pack_name": pack["name"], "slots": slots,
            "types": words["types"], "relations": words["relations"], "affects": words["affects"], "files": files(folder), "waiting": waiting, "recent": recent,
            "model": (local.config(folder.parent) or {}).get("name"), "mode": approval.mode(folder), "web": {True: "on", False: "off"}.get(info.get("web"), "automatic"),
            "web_now": mapkit.web_allowed(folder),
            "tools": [{"name": n, "role": role[:-1], "does": s.get("does", "")} for n, role, s in modules.tools(pack)]}


def tune(folder, name, text):
    """Set a parameter's value, or clear it back to its default when TEXT is empty. The choice is noted so the map can
    cite it. It records the value; nothing outside the map is reconfigured."""
    folder = Path(folder).resolve()
    items = {i["id"]: i for i in mapkit.build(folder)["items"]}
    item = items.get(name)
    if not item or item["type"] != "parameter":
        raise ValueError(f"{name} is not a parameter")
    doc = approval.document(folder)
    raw = (doc.get("items") or {}).get("parameter", {}).get(name) or {}
    proof = dict(raw.get("proof") or {})
    if not str(text).strip():
        proof.pop("value", None)
        changes = [{"set": name, "value": None, "proof": None}, *([{"set": name, "proof": proof}] if proof else [])]
    else:
        text = " ".join(str(text).split())
        value = yaml.safe_load(text) if text.lower() not in ("on", "off", "yes", "no") else text
        if not isinstance(value, (str, int, float)):
            raise ValueError("a value is one word or number")
        found = compat.knob({**item, "values": {**item["values"], "value": value}})
        if found["verdict"] == "fails":
            raise ValueError("; ".join(found["failures"]))
        said = f"The user set {name} to {text} in the dashboard."
        note = mapkit.save_note(folder, said, "the user, in the dashboard").relative_to(folder).as_posix()
        changes = [{"set": name, "value": value, "proof": {"value": f'stated | {note}:L3 | "{said}"'}}]
    done, problems = approval.save(folder, changes)
    if problems:
        raise ValueError("; ".join(problems))
    approval.log(folder, "tuned", done=[f"{name} = {text or 'default'}"])


def act(folder, body):
    folder, do = Path(folder).resolve(), body.get("do")
    if do == "tune":
        tune(folder, str(body.get("item")), body.get("value", ""))
    elif do in ("approve", "reject"):
        approval.decide(folder, str(body.get("id")), do == "approve")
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
        raise ValueError("not an action")
    return "ok"


def about(folder, name):
    """What the item page needs beyond the map: what a change to it affects."""
    found, _ = graph.impact(folder, name)
    return [{"id": node["id"], "via": path} for node, _, path in found]

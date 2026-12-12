"""What the content screen reads and does for one board. The person at the screen is the owner of the board: what they do
here saves directly (agents' changes wait as the approval setting says)."""

import json
from pathlib import Path

import yaml

import approval
import ledger
import local
import graphboard
import modules
import reshape
from board import Board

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
    built, info, pack = Board(folder).items(), card(folder), graphboard.pack_of(folder)
    waiting = [{"id": w["id"], "why": w.get("why") or approval.WHY[w["kind"]], "what": approval.describe(w["change"]),
                "same_as": (w.get("same") or {}).get("item"),
                "evidence": graphboard.many(w["change"].get("evidence")) + graphboard.many(w["change"].get("add_evidence"))}
               for w in Board(folder).waiting()]
    seen = {**built, "name": str(info.get("name") or folder.name), "pack_name": pack["name"],
            "types": built["style"]["types"], "relations": built["style"]["relations"], "files": files(folder), "waiting": waiting, "history": history(folder),
            "model": (local.config(folder.parent) or {}).get("name"), "mode": Board(folder).mode(), "web": {True: "on", False: "off"}.get(info.get("web"), "automatic"),
            "web_now": graphboard.web_allowed(folder),
            "tools": [{"name": n, "role": role[:-1], "does": s.get("does", "")} for n, role, s in modules.tools(pack)]}
    for run in graphboard.hooks(built["modules"], "screen"):
        seen.update(run(folder, built))
    return seen


def history(folder, last=300):
    """The History section: the latest ledger lines, newest first, each with what it did in a few words, and the
    chain's check (which reads every line: fine for a board's size, to be cached if ledgers grow large)."""
    rows = Board(folder).log(last)
    ok, problems = ledger.verify(folder)
    return {"lines": [{**ledger.shown(r), "what": ledger.summary(r)} for r in reversed(rows)], "ok": ok,
            "problems": problems[:20], "chained": any("prev" in r for r in rows)}


def act(folder, body):
    folder, do = Path(folder).resolve(), body.get("do")
    if do in reshape.SCREEN:
        return reshape.from_screen(folder, body)
    if do in ("approve", "reject"):
        Board(folder).decide(do, str(body.get("id")), "content view")
    elif do == "same":
        return Board(folder).decide("same", str(body.get("id")), "content view")
    elif do == "undo":
        Board(folder).decide("undo")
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
        offered = {k: v for found in graphboard.hooks(Board(folder).items().get("modules", []), "ACTIONS") for k, v in found.items()}
        if do not in offered:
            raise ValueError("not an action")
        offered[do](folder, body)
    return "ok"


def about(folder, name):
    """What the item page needs beyond the board: what a change to it affects."""
    found, _ = Board(folder).affected(name)
    return [{"id": node["id"], "via": path} for node, _, path in found]

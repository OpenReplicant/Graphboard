"""What the design module does, as the hooks the core calls on a board that has it. The judging itself is compat.py."""

import sys
from pathlib import Path

import yaml

import compat


def item(folder, item, fields, problems):
    """Keep an item's properties as written, what it requires of others, and where each property came from."""
    import graphboard
    item["values"] = {k: v for k, v in fields.items() if k in item["fields"]}
    item["written"] = list(item["values"])
    item["requires"], item["derive"], item["proof"] = fields.get("requires") or {}, fields.get("derive") or {}, {}
    wrong = compat.problems(item["requires"], item["derive"])
    problems.extend(f"{item['id']}: {p}" for p in wrong)
    if wrong:
        item["requires"], item["derive"] = {}, {}
    proof = fields.get("proof") or {}
    for prop, line in (proof.items() if isinstance(proof, dict) else []):
        if str(prop).partition(":")[0] in item["rel"]:
            continue   # a relation's proof, read by the core
        m = graphboard.EVIDENCE.match(str(line))
        if not m or prop not in item["values"]:
            problems.append(f"{item['id']}: proof of {prop} needs the property and an evidence line")
            continue
        status = graphboard.verify(folder, m[2], m[3])
        if status == "missing":
            problems.append(f"{item['id']}: quote not found at {m[2]} (proof of {prop})")
        item["proof"][prop] = {"trust": m[1], "source": m[2], "quote": m[3], "status": status}


def items(seen):
    """Once every item is read: work out derived values and judge fits. Returns (problems, gaps)."""
    bad, missing = compat.derive(seen)
    for one in seen.values():
        for prop in one["derive"]:
            if prop in one["values"] and prop not in one["written"]:
                v = one["values"][prop]
                one["fields"][prop] = f"{v:g}" if isinstance(v, float) else str(v)
    joined = compat.connections(seen)
    for c in joined:
        seen[c["id"]]["judged"] = [compat.summary(c)]
    for slot in seen.values():
        if slot["requires"]:
            options = [(i, compat.judge(i, slot, seen)) for i in seen.values() if slot["id"] in i["rel"].get("fills", [])]
            if options:
                slot["judged"] = [compat.summary({"title": i["title"], "verdict": compat.verdict(f, u), "failures": f, "unknowns": u})
                                  for i, (f, u, _) in options]
    unfit = [[c["id"], compat.summary(c)] for c in joined if c["verdict"] != "fits"]
    for one in seen.values():
        if one["type"] == "parameter":
            found = compat.knob(one)
            one["knob"] = found
            if found["verdict"] == "fails":
                unfit.append([one["id"], compat.summary(found)])
    return [f"{name}: {text}" for name, text in bad], missing + unfit


def screen(folder, built):
    """What the content screen needs beyond the items: each slot's options, judged."""
    by_id = {i["id"]: i for i in built["items"]}
    slots = {}
    for slot in built["items"]:
        if slot["type"] != "slot":
            continue
        found = []
        for option in built["items"]:
            if slot["id"] in option["rel"].get("fills", []):
                f, u, unsourced = compat.judge(option, slot, by_id) if slot["requires"] else ([], [], [])
                found.append({"id": option["id"], "verdict": compat.verdict(f, u) if slot["requires"] else "unjudged",
                              "failures": f, "unknowns": u, "unsourced": unsourced})
        slots[slot["id"]] = found
    return {"slots": slots}


def tune(folder, body):
    """Set a parameter's value, or clear it back to its default when the value is empty. The choice is noted so the board
    can cite it. It records the value; nothing outside the board is reconfigured."""
    import approval
    import graphboard
    folder, name, text = Path(folder).resolve(), str(body.get("item")), body.get("value", "")
    found = {i["id"]: i for i in graphboard.build(folder)["items"]}.get(name)
    if not found or found["type"] != "parameter":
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
        judged = compat.knob({**found, "values": {**found["values"], "value": value}})
        if judged["verdict"] == "fails":
            raise ValueError("; ".join(judged["failures"]))
        said = f"The user set {name} to {text} in the dashboard."
        note = graphboard.save_note(folder, said, "the user, in the dashboard").relative_to(folder).as_posix()
        changes = [{"set": name, "value": value, "proof": {"value": f'stated | {note}:L3 | "{said}"'}}]
    done, problems = approval.save(folder, changes, activity="tune", done=[f"{name} = {text or 'default'}"])
    if problems:
        raise ValueError("; ".join(problems))


ACTIONS = {"tune": tune}      # what the content screen's controls may ask for


def commands(sub):
    """The module's commands on the command line. Each sets handle=, which prints and returns an exit status."""
    def answer(run):
        def handle(args):
            try:
                run(args)
            except ValueError as e:
                print(e, file=sys.stderr)
                return 1
            return 0
        return handle

    def candidates(args):
        import graphboard
        found = compat.candidates(args.folder, args.slot)
        print(compat.text(args.slot, found))
        known = {q for _, q in graphboard.build(args.folder)["questions"]}
        new = [c for c in compat.questions(args.slot, found) if c["ask"] not in known]
        if args.ask and new:
            import approval
            approval.save(args.folder, new, activity="candidates")
            print(f"{len(new)} questions added")

    def connections(args):
        import graphboard
        by_id = {i["id"]: i for i in graphboard.build(args.folder)["items"]}
        print(compat.connections_text(compat.connections(by_id)))

    s = sub.add_parser("candidates")
    s.add_argument("folder", type=Path)
    s.add_argument("slot")
    s.add_argument("--ask", action="store_true")
    s.set_defaults(handle=answer(candidates))
    s = sub.add_parser("connections")
    s.add_argument("folder", type=Path)
    s.set_defaults(handle=answer(connections))


# Added to the description of the MCP edit tool on a board that has the module.
EDIT = """Items may carry derive: {property: expression}, requires: {property: {equals|one_of|has|min|max}, that: [rules]},
and proof: {property: evidence line}."""


def mcp_tools(folder):
    """The tools the board's MCP server offers when the board has the module."""
    def candidates(slot: str) -> str:
        """What can fill a slot, judged against its requires: fits, fails (why) or unknown (what to find out)."""
        return compat.text(slot, compat.candidates(folder, slot))

    def connections() -> str:
        """Every connection in the board judged: do the two ports it joins meet each other's requirements?"""
        import graphboard
        by_id = {i["id"]: i for i in graphboard.build(folder)["items"]}
        return compat.connections_text(compat.connections(by_id))

    return [candidates, connections]

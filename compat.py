"""What follows from properties: derived values, whether options fill slots, and whether connections fit. This is the
judging behind the design module (packs/design), which is how a board comes to use it.

derive: {property: expression}     a value that follows from others (see expr.py)
requires: {property: {...}}        on a slot, of an option; on a port, of the port it is joined to
          that: [expression, ...]  rules between several properties; bare names are the candidate's
Operators: equals (or just a value), one_of, has (all of these), min, max. A value written '@item.property', or
'=expression', is worked out; @self is the slot or port that requires.
A connection is an item that joins two ports, with its own sources and properties.

Everything comes out fits, fails (and why) or unknown (and what to find out)."""

import expr
from expr import Unknown

OPERATORS = ("equals", "one_of", "has", "min", "max")
ORDER = ("fits", "unknown", "fails")


def constraint(spec):
    return spec if isinstance(spec, dict) else {"equals": spec}


def rules(requires):
    that = requires.get("that")
    return [] if that is None else that if isinstance(that, list) else [that]


def expressions(spec):
    for wanted in constraint(spec).values():
        for one in wanted if isinstance(wanted, list) else [wanted]:
            if isinstance(one, str) and one.startswith(("=", "@")):
                yield one.removeprefix("=")


def problems(requires, derive):
    out = []
    if requires and not isinstance(requires, dict):
        out.append("requires: should be a mapping of property to what is required")
        requires = {}
    if derive and not isinstance(derive, dict):
        out.append("derive: should be a mapping of property to expression")
        derive = {}
    texts = [str(t) for t in (derive or {}).values()]
    for name, spec in (requires or {}).items():
        if name == "that":
            texts += [str(r) for r in rules(requires)]
        elif not constraint(spec) or set(constraint(spec)) - set(OPERATORS):
            out.append(f"requires {name}: not a requirement I know ({', '.join(OPERATORS)}, that)")
        else:
            texts += list(expressions(spec))
    for text in texts:
        try:
            expr.parse(text)
        except ValueError as e:
            out.append(str(e))
    return out


def sourced(item, prop):
    proof = item["proof"].get(prop)
    return bool(proof and proof["trust"] == "stated" and proof["status"] == "found")


class Values:
    """Properties across the board, working out derived ones as they are asked for."""

    def __init__(self, items):
        self.items, self.working, self.used = items, [], []

    def get(self, name, prop):
        item = self.items.get(name)
        if item is None:
            raise Unknown(f"{name}, which is not in the board")
        if prop in item["derive"] and prop not in item["values"]:
            if (name, prop) in self.working:
                raise ValueError(f"{name}'s {prop} depends on itself")
            self.working.append((name, prop))
            before = len(self.used)
            try:
                result = expr.evaluate(item["derive"][prop], self.reader(item, item))
            finally:
                self.working.pop()
            item["values"][prop] = round(result, 6) if isinstance(result, float) else result
            ok = all(sourced(self.items[n], p) for n, p in self.used[before:])
            item["proof"][prop] = {"trust": "stated" if ok else "inferred", "status": "found",
                                   "source": "derived", "quote": item["derive"][prop]}
        if prop == "value" and item["values"].get(prop) is None and item["type"] == "parameter":
            prop = "default"
        if item["values"].get(prop) is None:
            raise Unknown(f"{name}'s {prop}")
        self.used.append((name, prop))
        return item["values"][prop]

    def reader(self, bare, me):
        """The lookup for an expression whose bare names are BARE's properties and whose @self is ME."""
        def lookup(kind, name, prop):
            if kind is None:
                return self.get(bare["id"], prop)
            if kind == "":
                return self.get(me["id"] if name == "self" else name, prop)
            if kind == ">":
                return [self.get(t, prop) for t in me["rel"].get(name, []) if t in self.items]
            return [self.get(i, prop) for i, item in self.items.items() if me["id"] in item["rel"].get(name, [])]
        return lookup


def derive(items):
    """Fill in every derived value. Returns (problems, gaps) as [[id, text]]."""
    values, bad, gaps = Values(items), [], []
    for name, item in items.items():
        for prop in item["derive"]:
            if prop in item["written"]:
                bad.append([name, f"{prop} is both given and derived; keep one"])
                continue
            try:
                values.get(name, prop)
            except Unknown as e:
                gaps.append([name, f"{item['title']}: {prop} cannot be worked out without {e}"])
            except ValueError as e:
                bad.append([name, str(e)])
    return bad, gaps


def judge(option, asker, items):
    """Does OPTION meet what ASKER requires? (failures, unknowns, properties that passed without a stated source)."""
    values = Values(items)
    failures, unknowns, unsourced = [], [], []

    def work_out(wanted):
        if isinstance(wanted, list):
            return [work_out(w) for w in wanted]
        if isinstance(wanted, str) and wanted.startswith(("=", "@")):
            return expr.evaluate(wanted.removeprefix("="), values.reader(option, asker))
        return wanted

    for prop, spec in asker["requires"].items():
        if prop == "that":
            continue
        try:
            have = expr.value(values.get(option["id"], prop))
        except Unknown:
            unknowns.append(prop)
            continue
        listed = have if isinstance(have, list) else [have]
        passed = True
        for op, wanted in constraint(spec).items():
            try:
                wanted = expr.value(work_out(wanted))
            except Unknown as e:
                unknowns.append(str(e))
                passed = False
                continue
            several = wanted if isinstance(wanted, list) else [wanted]
            if op in ("min", "max"):
                if not all(isinstance(v, (int, float)) for v in (have, wanted)):
                    unknowns.append(f"{prop} as a number")
                    passed = False
                    continue
                ok = have >= wanted if op == "min" else have <= wanted
            elif op == "has":
                ok = all(w in listed for w in several)
            elif op == "one_of":
                ok = any(h in several for h in listed)
            else:
                ok = wanted in listed
            if not ok:
                failures.append(f"{prop} is {', '.join(map(str, listed))}; needs {op.replace('_', ' ')} "
                                f"{', '.join(map(str, several))}")
                passed = False
        if passed and not sourced(option, prop):
            unsourced.append(prop)
    for rule in rules(asker["requires"]):
        before = len(values.used)
        try:
            if not expr.evaluate(str(rule), values.reader(option, asker)):
                failures.append(f"does not hold: {rule}")
                continue
        except Unknown as e:
            unknowns.append(str(e).removeprefix(f"{option['id']}'s "))
            continue
        unsourced += [p for n, p in values.used[before:] if n == option["id"] and not sourced(option, p) and p not in unsourced]
    return failures, list(dict.fromkeys(unknowns)), unsourced


def verdict(failures, unknowns):
    return "fails" if failures else "unknown" if unknowns else "fits"


def knob(item):
    """A parameter judged: its value (or default) against its min, max and choices."""
    values = item["values"]
    now = values.get("value", values.get("default"))
    failures, unknowns = [], []
    if now is None:
        unknowns.append("its value")
    else:
        v = expr.value(now)
        for bound, ok in (("min", lambda a, b: a >= b), ("max", lambda a, b: a <= b)):
            if bound in values:
                limit = expr.value(values[bound])
                if not all(isinstance(x, (int, float)) for x in (v, limit)):
                    failures.append(f"{now} cannot be compared with {bound} {values[bound]}")
                elif not ok(v, limit):
                    failures.append(f"{now} is {'under' if bound == 'min' else 'over'} the {bound} {values[bound]}")
        choices = values.get("choices")
        if choices is not None and v not in expr.value(choices if isinstance(choices, list) else [choices]):
            failures.append(f"{now} is not one of {', '.join(map(str, choices if isinstance(choices, list) else [choices]))}")
    return {"id": item["id"], "title": item["title"], "verdict": verdict(failures, unknowns), "now": now,
            "set": "value" in values, "failures": failures, "unknowns": unknowns}


def connections(items):
    """Every item that joins ports, judged: each port's requirements against the port at the other end."""
    out = []
    for name, item in items.items():
        ends = [e for e in item["rel"].get("joins", []) if e in items]
        if "joins" not in item["rel"]:
            continue
        failures, unknowns = [], []
        if len(ends) != 2:
            unknowns.append("two ports to join")
        else:
            for asker, other in (ends, ends[::-1]):
                if items[asker]["requires"]:
                    f, u, _ = judge(items[other], items[asker], items)
                    failures += [f"{other} for {asker}: {x}" for x in f]
                    unknowns += [x if "'s " in x else f"{other}'s {x}" for x in u]
            if not items[ends[0]]["requires"] and not items[ends[1]]["requires"]:
                unknowns.append("what either port requires")
        out.append({"id": name, "title": item["title"], "ends": ends, "verdict": verdict(failures, unknowns),
                    "failures": failures, "unknowns": list(dict.fromkeys(unknowns))})
    return out


def candidates(folder, slot):
    """The options for SLOT, judged, fits first. Options are what fills the slot, and anything of the same kind."""
    import graphboard
    items = {i["id"]: i for i in graphboard.build(folder)["items"]}
    if slot not in items:
        raise ValueError(f"no item called {slot!r}")
    asked = items[slot]
    if not asked.get("requires"):
        raise ValueError(f"{slot} requires nothing yet: say what an option must be like (requires:)")
    kind = asked["values"].get("kind")
    pool = [i for i in items.values() if i["id"] != slot and
            (slot in i["rel"].get("fills", []) or (kind and i["values"].get("kind") == kind and i["type"] != asked["type"]))]
    out = []
    for option in pool:
        failures, unknowns, unsourced = judge(option, asked, items)
        out.append({"id": option["id"], "title": option["title"], "verdict": verdict(failures, unknowns),
                    "failures": failures, "unknowns": unknowns, "unsourced": unsourced})
    return sorted(out, key=lambda c: (ORDER.index(c["verdict"]), len(c["unsourced"]), c["id"]))


def questions(slot, found):
    """Changes that ask for what is missing before an option can be judged."""
    return [{"ask": f"For {slot}: what is {c['title']}'s {', '.join(c['unknowns'])}?", "about": c["id"]}
            for c in found if c["verdict"] == "unknown"]


def summary(entry):
    why = entry["failures"] or [f"find out {u}" for u in entry["unknowns"]]
    return f"{entry['title']}: {entry['verdict']}" + (f" ({'; '.join(why)})" if why else "")


def lines(entry):
    out = [f"  {entry['verdict'].upper():8}{entry['id']}: {entry['title']}"]
    out += [f"            fails: {f}" for f in entry["failures"]]
    if entry["unknowns"]:
        out.append(f"            find out: {', '.join(entry['unknowns'])}")
    if entry.get("unsourced") and entry["verdict"] != "fails":
        out.append(f"            no stated source for: {', '.join(entry['unsourced'])}")
    return out


def text(slot, found):
    if not found:
        return f"nothing in this board is offered for {slot}"
    return "\n".join([f"for {slot}:", *[l for c in found for l in lines(c)]])


def connections_text(found):
    return "\n".join(l for c in found for l in lines(c)) or "nothing in this board joins ports"

"""Rename, merge and retype: put right what an item is called, whether two are one, and what kind of thing it is.

    {rename: item, to: new-name, title: New name}     either to or title; every link, question and mention follows
    {merge: item, into: other}                        the two become `other`; nothing is lost, nothing new is made
    {retype: item, type: t}
    {rename_type: t, to: new}      {rename_relation: r, to: new}      the board's own words, wherever they are used

An old name stays on the item (or the type's or relation's definition) as aliases:, so it can still be found. In a
merge the kept item's values stay as they are; what the other said differently goes under was: and becomes a question
for the user. Only board.yaml and what waits for approval are rewritten: sources and notes stay as they are.

The core calls apply() for these changes and carried() to compare problems; approval calls in_order() and
follow_queue(), so that what waits still means the same item; remember asks current() and now_called()."""

import re

import history

VERBS = {"rename": {"to", "title", "add_evidence"}, "merge": {"into", "add_evidence"}, "retype": {"type", "add_evidence"},
         "rename_type": {"to"}, "rename_relation": {"to"}}                      # verb -> what else may be sent with it
SINGLE = ("partOf",)            # links an item has one of; others add up
ITEM_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,59}")
WORD = re.compile(r"[A-Za-z][A-Za-z0-9_-]{0,59}")                               # a type or relation
REF = re.compile(r"@([<>]?)([A-Za-z][\w-]*)(?=\.[A-Za-z])")                     # in an expression: @item. or @<relation.
OWN = ("title", "evidence", "was", "aliases", "proof", "requires", "derive", "link_fields")    # merged each in its own way

many = history.many


def text(value):
    return ", ".join(str(v) for v in value) if isinstance(value, list) else str(value)


def unique(values):
    seen = {}
    for v in values:
        seen.setdefault(str(v), v)
    return list(seen.values())


def shaped(values):
    """Targets as a board writes them: none, one, or a list."""
    return None if not values else values[0] if len(values) == 1 else values


def keyed(mapping, old, new):
    """MAPPING with the key OLD called NEW, in the same place."""
    items = [(new if str(k) == old else k, v) for k, v in mapping.items() if str(k) != new or v or new == old]
    mapping.clear()
    mapping.update(items)


def swapped(value, old, new):
    """A link's value with the target OLD now NEW, said once."""
    if not any(str(v) == old for v in many(value)):
        return value
    out = unique([new if str(v) == old else v for v in many(value)])
    return out if isinstance(value, list) else out[0]


def rekeyed(fields, old, new, relation=False):
    """Link fields and link proofs are keyed relation:target: follow a renamed target, or with RELATION a relation."""
    for part in ("link_fields", "proof"):
        if isinstance(fields.get(part), dict):
            out = {}
            for key, value in fields[part].items():
                head, colon, tail = str(key).partition(":")
                if relation and head == old:
                    head = new
                elif not relation and colon and tail == old:
                    tail = new
                out[head + colon + tail] = value
            fields[part] = out


# ---- expressions in requires: and derive:

def rewritten(expression, old, new, relation):
    def one(m):
        mine = bool(m[1]) == relation and m[2] == old and (relation or old != "self")
        return f"@{m[1]}{new}" if mine else m[0]
    return REF.sub(one, expression)


def expressions(fields, old, new, relation=False):
    """Point the expressions in FIELDS at NEW instead of OLD: an item's name, or with RELATION a relation's."""
    def walk(value, always):
        if isinstance(value, dict):
            return {k: walk(v, always or k == "that") for k, v in value.items()}
        if isinstance(value, list):
            return [walk(v, always) for v in value]
        if isinstance(value, str) and (always or value.startswith(("=", "@"))):
            return rewritten(value, old, new, relation)
        return value
    for key, always in (("requires", False), ("derive", True)):
        if isinstance(fields.get(key), dict):
            fields[key] = walk(fields[key], always)


# ---- the board as it is written

def everything(doc):
    """name -> (type, fields) for every item in DOC."""
    return {str(n): (t, f) for t, group in doc["items"].items() for n, f in (group or {}).items()}


def held(doc, name):
    """(type, the name as written, fields) of the item NAME."""
    for type_, group in doc["items"].items():
        for key in group or {}:
            if str(key) == name:
                if group[key] is None:
                    group[key] = {}
                return type_, key, group[key]
    raise ValueError(f"{name}: not in the board")


def own(doc, kind):
    """The board's own types or relations, as a mapping that can be changed."""
    ontology = doc.get("ontology") or {}
    found = ontology.get(kind) or {}
    if isinstance(found, list):
        found = ontology[kind] = dict.fromkeys(found)
    return found


def also_called(fields, *names):
    """Keep NAMES as aliases of the item with FIELDS, leaving out what it is called now."""
    current = {str(fields.get("title") or "").casefold()}
    out = {}
    for name in [*many(fields.get("aliases")), *names]:
        if name and str(name).casefold() not in current:
            out.setdefault(str(name).casefold(), str(name))
    return list(out.values())


def named(fields, slug, *names):
    kept = [n for n in also_called(fields, *names) if n.casefold() != slug.casefold()]
    if kept:
        fields["aliases"] = kept
    else:
        fields.pop("aliases", None)


def follow_item(doc, relations, old, new):
    """Every link, mention in history, expression and question about OLD is now about NEW."""
    for name, (_, fields) in everything(doc).items():
        if not isinstance(fields, dict):
            continue
        for relation in relations & set(fields):
            fields[relation] = swapped(fields[relation], old, new)
        for entry in many(fields.get("was")):
            if name != new and isinstance(entry, dict) and entry.get("property") in relations:
                entry["value"] = swapped(entry.get("value"), old, new)
        rekeyed(fields, old, new)
        expressions(fields, old, new)
    for question in doc.get("questions") or []:
        if isinstance(question, dict) and str(question.get("about")) == old:
            question["about"] = new


def entry(property_, value, because=()):
    return {"property": property_, "value": value, "until": history.today(),
            **({"because": list(because)} if because else {})}


def support(fields, lines):
    if lines:
        fields["evidence"] = unique([*many(fields.get("evidence")), *lines])


# ---- the five changes

def rename(doc, change, relations):
    old = str(change["rename"])
    _, key, fields = held(doc, old)
    new = str(change.get("to") or old)
    title = change.get("title")
    if new == old and (not title or title == fields.get("title")):
        raise ValueError(f"rename {old}: say the new name (to) or the new title")
    if new != old:
        if not ITEM_NAME.fullmatch(new):
            raise ValueError(f"rename {old}: a name is letters, digits and dashes, not {new!r}")
        if new in everything(doc):
            raise ValueError(f"rename {old}: {new} is already in the board; if they are one thing, merge them")
    before = fields.get("title")
    if title:
        fields["title"] = str(title)
    named(fields, new, *([old] if new != old else []), *([before] if title else []))
    support(fields, many(change.get("add_evidence")))
    if new != old:
        type_ = held(doc, old)[0]
        keyed(doc["items"][type_], old, new)
        follow_item(doc, relations, old, new)
    return [f"renamed {old} to {new}" if new != old else f"retitled {old}: {title}"]


def merge(doc, change, relations):
    a, b = str(change["merge"]), str(change.get("into") or "")
    if a == b:
        raise ValueError(f"merge {a}: it cannot be merged into itself")
    (type_a, key_a, from_), (type_b, _, into) = held(doc, a), held(doc, b)
    for name, fields in ((a, from_), (b, into)):
        for part in ("proof", "requires", "derive"):
            if not isinstance(fields.get(part) or {}, dict):
                raise ValueError(f"merge {a}: {name}'s {part} is not a mapping; put that right first")
    evidence = many(from_.get("evidence"))
    moved, gone, asks = [], [], []
    proofs = dict(from_.get("proof") or {})
    kept_proof = dict(into.get("proof") or {})

    def differs(what, mine, theirs, because=()):
        gone.append({**entry(what, theirs, because or evidence), "from": a})
        asks.append(f"Merged {a} into {b}: {what} is kept as {text(mine)}; {a} had {text(theirs)}. Is the kept one right?")

    def proof(prop):
        if prop not in proofs:
            return
        if prop not in kept_proof:
            kept_proof[prop] = proofs[prop]
        elif kept_proof[prop] != proofs[prop]:
            moved.append(proofs[prop])

    if type_a != type_b:
        differs("type", type_b, type_a)
    derived = into.get("derive") or {}
    for prop, value in from_.items():
        if prop in OWN or prop in relations:
            continue
        mine = into.get(prop)
        listed = isinstance(value, list) or isinstance(mine, list)
        simple = all(isinstance(v, (str, int, float)) for v in [*many(value), *many(mine)])
        if prop in derived:
            differs(prop, f"derived ({derived[prop]})", value, [proofs[prop]] if prop in proofs else ())
        elif mine is None:
            into[prop] = value
            proof(prop)
        elif str(mine) == str(value):
            proof(prop)
        elif listed and simple:
            into[prop] = unique([*many(mine), *many(value)])
            proof(prop)
        else:
            differs(prop, mine, value, [proofs[prop]] if prop in proofs else ())
    for prop, expression in (from_.get("derive") or {}).items():
        mine = (into.get("derive") or {}).get(prop)
        if mine is None and prop not in into:
            into.setdefault("derive", {})[prop] = expression
        elif str(mine) != str(expression):
            differs(f"derive {prop}", into.get(prop) if mine is None else mine, expression)
    for prop, spec in (from_.get("requires") or {}).items():
        wanted = into.setdefault("requires", {})
        if prop not in wanted:
            wanted[prop] = spec
        elif prop == "that":
            wanted[prop] = unique([*many(wanted[prop]), *many(spec)])
        elif wanted[prop] != spec:
            differs(f"requires {prop}", str(wanted[prop]), str(spec))

    # Links: both sets, less any that would now point at the item itself; those are kept as history.
    for relation in [r for r in unique([*into, *from_]) if r in relations]:
        sides = []
        for owner, fields in ((b, into), (a, from_)):
            targets = many(fields.get(relation))
            for target in targets:
                if str(target) in (a, b):
                    gone.append(entry("link", f"{owner} {relation} {target}", many(fields.get("evidence"))))
            sides.append([t for t in targets if str(t) not in (a, b)])
        mine, theirs = sides
        if relation in SINGLE and mine and theirs and {str(t) for t in mine} != {str(t) for t in theirs}:
            differs(relation, shaped(mine), shaped(theirs))
            theirs = []
        links = shaped(unique([*mine, *theirs]))
        if links is None:
            into.pop(relation, None)
        else:
            into[relation] = links

    # History: both, in the order things stopped being so. A past link between the two is said in words.
    past = []
    for owner, fields in ((b, into), (a, from_)):
        for old in many(fields.get("was")):
            if not isinstance(old, dict):
                past.append(old)
                continue
            old = {**old, **({"from": a} if owner == a else {})}
            if old.get("property") in relations:
                targets = many(old.get("value"))
                rest = [t for t in targets if str(t) not in (a, b)]
                for target in targets:
                    if str(target) in (a, b):
                        past.append({**old, "property": "link", "value": f"{owner} {old['property']} {target}"})
                if not rest:
                    continue
                if len(rest) < len(targets):
                    old["value"] = shaped(rest)
            past.append(old)
    past += gone
    if past:
        into["was"] = sorted(past, key=lambda w: str(w.get("until", "")) if isinstance(w, dict) else "")
    rekeyed(from_, a, b)
    carried_over = {**(from_.get("link_fields") or {}), **(into.get("link_fields") or {})}
    carried_over = {k: v for k, v in carried_over.items() if k.partition(":")[2] not in (a, b)}
    if carried_over:
        into["link_fields"] = carried_over
    else:
        into.pop("link_fields", None)
    if kept_proof:
        into["proof"] = kept_proof
    support(into, [*evidence, *moved, *many(change.get("add_evidence"))])
    named(into, b, a, from_.get("title"), *many(from_.get("aliases")))

    del doc["items"][type_a][key_a]
    follow_item(doc, relations, a, b)
    questions = doc.get("questions") or []
    asked = [*questions, *({"about": b, "ask": ask} for ask in asks)]
    once = list({(str(q.get("about")), str(q.get("ask"))) if isinstance(q, dict) else str(q): q for q in asked}.values())
    if once:
        doc["questions"] = once
    return [f"merged {a} into {b}" + (f"; {len(asks)} differences kept under was: and asked about" if asks else "")]


def retype(doc, change, types):
    name, new = str(change["retype"]), str(change.get("type") or "")
    old, key, fields = held(doc, name)
    if new not in types:
        raise ValueError(f"retype {name}: there is no type {new!r}; define it first")
    if new == old:
        raise ValueError(f"retype {name}: it is a {new} already")
    because = many(change.get("add_evidence"))
    fields.setdefault("was", []).append(entry("type", old, because))
    support(fields, because)
    del doc["items"][old][key]
    if not doc["items"].get(new):
        doc["items"][new] = {}
    doc["items"][new][key] = fields
    return [f"{name} is now a {new}, not a {old}"]


def renamed_word(doc, kind, old, new, taken):
    """Move the board's own type or relation OLD to NEW in its ontology, remembering the old name."""
    mine = own(doc, kind)
    one = kind[:-1]
    if old not in mine:
        why = "the pack defines it" if old in taken else "this board has none of that name"
        raise ValueError(f"cannot rename the {one} {old}: {why}")
    if not WORD.fullmatch(new):
        raise ValueError(f"{new!r} cannot be used as a name")
    if new in mine or new in taken:
        raise ValueError(f"cannot rename the {one} {old}: there is already a {one} {new}")
    spec = mine[old]
    spec = {"term": spec} if isinstance(spec, str) else {"labels": spec} if isinstance(spec, list) else dict(spec or {})
    spec["aliases"] = [n for n in unique([*many(spec.get("aliases")), old]) if n != new]
    keyed(mine, old, new)
    mine[new] = spec


def rename_type(doc, change, types):
    old, new = str(change["rename_type"]), str(change.get("to") or "")
    if doc["items"].get(new):
        raise ValueError(f"cannot rename the type {old}: items are already filed under {new}")
    renamed_word(doc, "types", old, new, types)
    if old in doc["items"]:
        keyed(doc["items"], old, new)
    for _, fields in everything(doc).values():
        for w in many((fields or {}).get("was")):
            if isinstance(w, dict) and w.get("property") == "type" and w.get("value") == old:
                w["value"] = new
    return [f"renamed the type {old} to {new}"]


def rename_relation(doc, change, relations, reserved):
    old, new = str(change["rename_relation"]), str(change.get("to") or "")
    if new in reserved:
        raise ValueError(f"{new!r} cannot be used as a name")
    used = [n for n, (_, f) in everything(doc).items() if new in (f or {})]
    if used:
        raise ValueError(f"cannot rename the relation {old}: {used[0]} already has a property {new}")
    renamed_word(doc, "relations", old, new, relations)
    for _, fields in everything(doc).values():
        if not isinstance(fields, dict):
            continue
        if old in fields:
            keyed(fields, old, new)
        for w in many(fields.get("was")):
            if isinstance(w, dict) and w.get("property") == old:
                w["property"] = new
        rekeyed(fields, old, new, relation=True)
        expressions(fields, old, new, relation=True)
    return [f"renamed the relation {old} to {new}"]


def verb(change):
    """Which of VERBS CHANGE is, or None."""
    return next((v for v in VERBS if v in change), None)


def apply(doc, change, pack, reserved):
    """Make one such change to a board.yaml's contents (DOC, changed in place). PACK: the board's loaded pack."""
    do = verb(change)
    extra = set(change) - {do} - VERBS[do]
    if extra:
        raise ValueError(f"{do} takes only {', '.join(sorted(VERBS[do]))}, not {', '.join(sorted(map(str, extra)))}")
    types = set(pack["types"]) | set(own(doc, "types"))
    relations = set(pack["relations"]) | set(own(doc, "relations"))
    if do == "rename":
        return rename(doc, change, relations)
    if do == "merge":
        return merge(doc, change, relations)
    if do == "retype":
        return retype(doc, change, types)
    if do == "rename_type":
        return rename_type(doc, change, set(pack["types"]))
    return rename_relation(doc, change, set(pack["relations"]), reserved)


def carried(problems, changes):
    """PROBLEMS the board had, also as they read once CHANGES have renamed or merged their items: moving a problem to
    another name is not adding one."""
    out = list(problems)
    for change in changes:
        old, new = {"rename": ("rename", "to"), "merge": ("merge", "into")}.get(verb(change), (None, None))
        if old and change.get(new):
            out += [f"{change[new]}: {p.removeprefix(f'{change[old]}: ')}" for p in out if p.startswith(f"{change[old]}: ")]
    return out


# ---- what is still waiting for approval

def follow(waiting, made, relations):
    """The waiting change as it reads after MADE, a rename, merge or retype, has been saved. A drop, rename or retype
    of something merged away is left as it was, to be refused: it must not fall on what it was merged into."""
    do, c = verb(made), dict(waiting)
    if do in ("rename", "merge"):
        old = str(made[do])
        new = str(made.get("to" if do == "rename" else "into") or old)
        if new == old:
            return c
        mine = str(c.get("set")) == old
        for key in ("set", "about", "into", *(("drop", "rename", "retype", "merge") if do == "rename" else ())):
            if key in c and str(c[key]) == old:
                c[key] = new
        if mine and do == "merge":                  # it adds to the kept item; it does not rewrite what it rests on
            c.pop("type", None)
            c.pop("title", None)
            if "evidence" in c:
                c["add_evidence"] = unique([*many(c.pop("evidence")), *many(c.get("add_evidence"))])
        for relation in relations & set(c):
            before = c[relation]
            c[relation] = swapped(before, old, new)
            if do == "merge" and str(c.get("set")) == new and before is not None:
                rest = [t for t in many(c[relation]) if str(t) != new]
                if not rest:
                    del c[relation]
                elif len(rest) < len(many(c[relation])):
                    c[relation] = shaped(rest)
        expressions(c, old, new)
        if "merge" in c and str(c["merge"]) == str(c.get("into")):
            return dict(waiting)
    elif do == "retype":
        if str(c.get("set")) == str(made["retype"]):
            c.pop("type", None)
    elif do in ("rename_type", "rename_relation"):
        old, new = str(made[do]), str(made.get("to"))
        if do == "rename_type":
            keys = ("type", "define_type", "drop_type", "rename_type")
        else:
            keys = ("define_relation", "drop_relation", "rename_relation")
            if "set" in c:
                keyed(c, old, new)
                expressions(c, old, new, relation=True)
        for key in keys:
            if str(c.get(key)) == old:
                c[key] = new
    return c


def in_order(changes, relations):
    """Waiting changes about to be saved together: each reads as it should after the reshapes ahead of it."""
    out, made = [], []
    for change in changes:
        for one in made:
            change = follow(change, one, relations)
        out.append(change)
        if verb(change):
            made.append(change)
    return out


def follow_queue(entries, saved, relations):
    """(ENTRIES, waiting, after the SAVED changes; [[as it is now, as it was]] for those that changed, for undo)."""
    made = [c for c in saved if verb(c)]
    out, moved = [], []
    for waiting in entries:
        now, why = waiting["change"], []
        for one in made:
            after = follow(now, one, relations)
            if after != now and verb(one) == "merge":
                why.append(f"was about {one['merge']} before it was merged into {one['into']}")
            now = after
        if now == waiting["change"]:
            out.append(waiting)
            continue
        changed = {**waiting, "change": now}
        if why:
            changed["why"] = "; ".join([*([waiting["why"]] if waiting.get("why") else []), *why])
        out.append(changed)
        moved.append([changed, waiting])
    return out, moved


# ---- old names

def now_called(items, said, slug):
    """The items (name -> fields) that SAID was once the name of, when no item is called that now."""
    wanted = slug(str(said))
    if not wanted or wanted in items:
        return []
    return [n for n, f in items.items() if any(slug(str(a)) == wanted for a in many(f.get("aliases")))]


def current(items, said, slug):
    """SAID, or the one item it is an earlier name of."""
    found = now_called(items, said, slug) if said else []
    return found[0] if len(found) == 1 else said


def word_now(doc, kind, said):
    """What the board's own type or relation once called SAID is called now, or None."""
    words = (doc.get("ontology") or {}).get(kind)
    for name, spec in (words if isinstance(words, dict) else {}).items():
        if isinstance(spec, dict) and any(str(a).casefold() == str(said).casefold() for a in many(spec.get("aliases"))):
            return str(name)
    return None


# ---- the person at the screen, whose changes save directly

SCREEN = ("rename", "retype", "merge")


def from_screen(folder, body, agent=None):
    """What the item page's controls do. Returns the name of the item afterwards. AGENT: the person at the screen."""
    import approval
    import graphboard
    do, name, to = body["do"], str(body.get("item")), str(body.get("to") or "").strip()
    if do == "rename":
        slug = graphboard.slugify(to)
        if not slug:
            raise ValueError("the name needs a letter or a number")
        change, after = {"rename": name, "title": to, **({"to": slug} if slug != name else {})}, slug
    elif do == "retype":
        change, after = {"retype": name, "type": to}, name
    else:
        change, after = {"merge": name, "into": to}, to
    _, problems = approval.save(folder, [change], agent, activity=do)        # its ledger line holds the change
    if problems:
        raise ValueError("; ".join(problems))
    return after

"""Who gets to save. Each map has a setting, approve: in client.yaml, that only a person changes:

    review   every change waits
    add      sourced additions save; the rest waits (the default)
    auto     everything that passes the checks saves

What waits sits in .mapkit/queue.json until approved or rejected; every decision is appended to .mapkit/log.jsonl,
and each save keeps the map as it was, so it can be undone. No setting saves a change the checks refuse."""

import datetime
import difflib
import hashlib
import json
import re
from pathlib import Path

import yaml

import mapkit
import reshape
import same

MODES = ("review", "add", "auto")
WHY = {"add": "a sourced addition", "inferred": "rests on inference, recall or an unchecked source",
       "change": "changes or removes what exists", "ontology": "changes the ontology",
       "catalog": "goes to the shared catalog, which every map reads"}


def mode(folder):
    try:
        set_to = (yaml.safe_load((Path(folder) / "client.yaml").read_text()) or {}).get("approve")
    except (OSError, yaml.YAMLError, AttributeError):
        return "review"
    return set_to if set_to in MODES else "add"


def allowed(setting):
    return {"review": set(), "add": {"add"}, "auto": set(WHY)}[setting]


def document(folder):
    try:
        doc = yaml.safe_load((Path(folder) / "map.yaml").read_text())
    except FileNotFoundError:
        doc = None
    return doc if isinstance(doc, dict) else {}


def kind(folder, change, items):
    """add, inferred, change or ontology. ITEMS: name -> fields, as the map is now."""
    if "ask" in change:
        return "add"
    if {"define_type", "define_relation", "drop_type", "drop_relation", "rename_type", "rename_relation"} & set(change):
        return "ontology"
    if "set" not in change:
        return "change"
    old = items.get(str(change["set"]))
    proof = change.get("proof") if isinstance(change.get("proof"), dict) else {}
    quotes = mapkit.many(change.get("evidence")) + mapkit.many(change.get("add_evidence")) + mapkit.many(list(proof.values()) or None)
    for line in quotes:
        m = mapkit.EVIDENCE.match(line)
        if not m or m[1] != "stated" or mapkit.verify(Path(folder).resolve(), m[2], m[3]) != "found":
            return "inferred"
    if old is None:
        return "add" if quotes else "inferred"
    for key, value in change.items():
        if key in ("set", "type", "add_evidence"):
            continue
        if key == "proof":
            if set(proof) & set((old or {}).get("proof") or {}):
                return "change"
            continue
        before = old.get(key)
        grows = before is None or (isinstance(value, list) and set(mapkit.many(before)) <= set(mapkit.many(value)))
        if key == "evidence" or value is None or not (grows or before == value) or not (change.get("add_evidence") or key in proof):
            return "change"
    return "add"


def store(folder):
    path = Path(folder) / ".mapkit"
    (path / "history").mkdir(parents=True, exist_ok=True)
    return path


def items_of(folder):
    """name -> fields of the items in the map as saved."""
    return {str(n): f or {} for g in (document(folder).get("items") or {}).values() for n, f in (g or {}).items()}


def queue(folder):
    try:
        return json.loads((Path(folder) / ".mapkit" / "queue.json").read_text())
    except FileNotFoundError:
        return []


def keep_queue(folder, entries):
    (store(folder) / "queue.json").write_text(json.dumps(entries, indent=1, ensure_ascii=False, default=str))


def log(folder, action, **what):
    entry = {"at": datetime.datetime.now().isoformat(timespec="seconds"), "action": action, **what}
    with open(store(folder) / "log.jsonl", "a") as f:
        f.write(json.dumps(entry, ensure_ascii=False, default=str) + "\n")


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def save(folder, changes):
    """Apply CHANGES, keeping the map as it was. Returns (done, problems)."""
    path = Path(folder) / "map.yaml"
    before = path.read_text() if path.exists() else ""
    done, new, after = mapkit.edit_map(folder, changes)
    if not new:
        waiting, moved = reshape.follow_queue(queue(folder), changes, linking(after, queue(folder)))
        if moved:
            keep_queue(folder, waiting)
        history = store(folder) / "history"
        n = max((int(p.stem) for p in history.glob("*.json")), default=0) + 1
        (history / f"{n}.json").write_text(json.dumps({"before": before, "after": digest(path.read_text()), "done": done,
                                                       "queue": moved}, default=str))
    return done, new


def linking(data, waiting):
    """The names of links: those of the built map DATA, and those WAITING changes would add."""
    added = {str(e["change"]["define_relation"]) for e in waiting if "define_relation" in e["change"]}
    return added | set(data.get("style", {}).get("relations", ()))


BARE = re.compile(r"^\s*(stated|inferred)\s*\|\s*([^|]+?):L(\d+)\s*$")


def complete(folder, changes):
    """An evidence line that names a line but quotes nothing gets the whole line as its quote. It is marked inferred:
    pointing at a line is not saying it states the claim, so it waits for the user unless the setting is auto."""
    def one(line):
        m = BARE.match(str(line))
        if not m:
            return line
        path = (Path(folder) / m[2]).resolve()
        if not path.is_relative_to(Path(folder).resolve()) or not path.is_file():
            return line
        lines = path.read_text(errors="replace").splitlines()
        n = int(m[3])
        text = mapkit.squash(lines[n - 1]) if 0 < n <= len(lines) else ""
        return f'inferred | {m[2]}:L{n} | "{text}"' if text else line

    out = []
    for change in changes:
        if isinstance(change, dict):
            change = {k: [one(x) for x in mapkit.many(v)] if k in ("evidence", "add_evidence") else v for k, v in change.items()}
        out.append(change)
    return out


def near(word, known):
    """The one of KNOWN that WORD is most likely a respelling of, or None."""
    squeeze = lambda w: re.sub(r"[^a-z0-9]", "", w.lower()).removesuffix("s")
    same = [k for k in known if squeeze(k) == squeeze(word)]
    return (same or difflib.get_close_matches(word, list(known), n=1, cutoff=0.85) or [None])[0]


def described(name, fields, data):
    """An item, saved or waiting, as the same-or-new module reads it."""
    built = next((i for i in data["items"] if i["id"] == name), None)
    if built:
        known = [f"{k}: {v}" for k, v in built["fields"].items()] + [f"{r} {' '.join(t)}" for r, t in built["rel"].items()]
        aliases = built["aliases"]
        if aliases:                          # first, so that cutting what is known short keeps the old names
            known = [f"also called: {', '.join(aliases)}", *[k for k in known if not k.startswith("aliases: ")]]
        return {"name": name, "type": built["type"], "title": built["title"] if built["title"] != name else name.replace("-", " "),
                "known": "; ".join(known)[:300], **({"aliases": aliases} if aliases else {})}
    return {"name": name, "type": str(fields.get("type") or ""), "title": str(fields.get("title") or name.replace("-", " ")),
            "known": ""}


def remember(folder, name, type_, evidence, title="", part_of="", needs="", prop="", value="", link="", to="", instead=""):
    """One thing worth keeping, said flatly: for models that get a list of changes wrong. Returns lines."""
    name, type_ = mapkit.slugify(str(name)), mapkit.slugify(str(type_))
    if not name or not type_:
        return ["nothing written: give a name and a type"]
    items = items_of(folder)
    waiting = [e["change"] for e in queue(folder)]
    items.update({str(c["set"]): c for c in waiting if "set" in c and str(c["set"]) not in items})
    part_of, needs, to, instead = (reshape.current(items, x, mapkit.slugify) for x in (part_of, needs, to, instead))
    earlier = reshape.now_called(items, name, mapkit.slugify)
    if earlier:
        return [f"nothing written: {name} is an earlier name of {', '.join(earlier)}. Send name={earlier[0]} to add to it. "
                "If this is another thing, give it a name of its own"]
    data = mapkit.build(folder)
    types, links, machinery = mapkit.everyday(data)
    known = set(types) | {c["define_type"] for c in waiting if "define_type" in c}
    links = set(links) | {c["define_relation"] for c in waiting if "define_relation" in c}
    if type_ in machinery:
        return [f"nothing written: {type_} is part of the map's machinery, not a kind of thing. Give an ordinary type; "
                "for a detail about an item, send that item with property and value"]
    for words, said, have in (("types", type_, known), ("relations", str(link).strip(), links)):
        now = said not in have and reshape.word_now(document(folder), words, said)
        if now:
            return [f"nothing written: {said} is now called {now}. Use that"]
    if type_ not in known and near(type_, known):
        return [f"nothing written: there is no type {type_}, but there is {near(type_, known)}. Use that, or a clearly different word"]
    item = {"set": name, "type": type_, **({"title": title} if title else {})}
    item["add_evidence" if name in items else "evidence"] = [evidence]
    link, new_link = str(link).strip(), []
    instead = mapkit.slugify(str(instead)) if instead else ""
    if (to and not link) or (link and not (to or instead)):
        return ["nothing written: a link needs both its name (link) and the item it goes to (to)"]
    if link:
        found = link if link in links else near(link, links)
        if found and found != link:
            return [f"nothing written: there is no link {link}, but there is {found}. Use that, or a clearly different word"]
        if not found:
            link = link if mapkit.NAME.match(link) else mapkit.slugify(link)      # keeps ownedBy as written
            new_link = [{"define_relation": link, "note": f"added from conversation: {title or name}"}]
    held = dict(items.get(name) or {})          # the item as it will be once what waits is approved
    for c in waiting:
        if str(c.get("set")) == name:
            held.update(c)
    for rel, target in (("partOf", part_of), ("needs", needs), (link, to)):
        target = mapkit.slugify(str(target)) if target else ""
        if target and target not in items:
            return [f"nothing written: there is no item {target} yet; remember it first"]
        drop = instead if rel and rel == (link or ("partOf" if part_of else "needs" if needs else "")) else ""
        if not rel or not (target or drop):
            continue
        before = mapkit.many(held.get(rel))
        if drop and drop not in before:
            return [f"nothing written: {name} has no {rel} link to {drop}"]
        if rel == "partOf":                     # a thing is part of one thing: a new whole replaces the old
            item[rel] = target or None
            continue
        after = [t for t in before if t != drop] + ([target] if target and target not in before else [])
        item[rel] = None if not after else after[0] if len(after) == 1 else after
    if prop and value != "":
        item[str(prop)] = value
    note, hold = [], None
    if name not in items:                       # about to make a new item: is it one we already have?
        match = mapkit.EVIDENCE.match(str(evidence))
        found = same.check(folder, {"name": name, "type": type_, "title": title or name.replace("-", " ")},
                           [described(n, f, data) for n, f in items.items() if n not in (part_of, needs, to)],
                           match[3].strip('"') if match else str(evidence))
        if found and found["verdict"] == "same" and not found["again"]:
            return [f"nothing written: {name} looks like {found['item']}, which the map has ({found['p']:.2f}). Send "
                    f"name={found['item']} to add to it. If it is really another thing, send this again unchanged and "
                    "the user will decide"]
        if found and found["verdict"] in ("same", "ask"):
            hold = {"why": f"may be the same as {found['item']} ({found['p']:.2f})",
                    "same": {"id": found["id"], "item": found["item"]}}
        if found and found["verdict"] == "unchecked":
            note = [f"not checked against what the map has: {found['why']}"]
    define = [] if type_ in known else [{"define_type": type_, "note": f"added from conversation: {title or name}"}]
    changes = [*define, *new_link, item]
    return note + submit(folder, changes, setting="review" if hold else None, hold=hold)


def submit(folder, changes, dry_run=False, to_catalog=False, setting=None, hold=None):
    """What an agent's edit does: check everything, save what the setting allows, queue the rest. Returns lines.
    HOLD: more to keep on a queued item, such as why it waits."""
    changes = complete(folder, changes) if isinstance(changes, list) else changes
    pending = [e["change"] for e in queue(folder)]
    again = [c for c in changes if c in pending] if isinstance(changes, list) else []
    changes = [c for c in changes if c not in pending] if again else changes
    already = [f"already waiting for the user, do not send it again: {describe(c)}" for c in again]
    if again and not changes:
        return already
    leans = False                 # on something that is itself waiting, such as a type not yet approved
    try:
        done, new, _ = mapkit.edit_map(folder, [dict(c) for c in changes], dry_run=True)
    except ValueError as error:
        done, new = [], [str(error)]
    if new and pending:
        try:
            both, left, _ = mapkit.edit_map(folder, [dict(c) for c in [*pending, *changes]], dry_run=True)
        except ValueError:
            both, left = [], new
        if not left:
            done, new, leans = both[len(pending):], [], True
    if new:
        return ["nothing written; these changes would add problems:", *new]
    setting = setting or mode(folder)
    items = items_of(folder)
    kinds = ["catalog" if to_catalog else kind(folder, c, items) for c in changes]
    held = {str(e["change"].get("set")): e["why"] for e in queue(folder) if e.get("same")} if not to_catalog else {}
    waits = lambda c, k: k not in allowed(setting) or (str(c.get("set")) in held and str(c.get("set")) not in items)
    now = [c for c, k in zip(changes, kinds) if not waits(c, k)]
    later = [(c, k) for c, k in zip(changes, kinds) if waits(c, k)]
    if leans:
        now, later = [], list(zip(changes, kinds))
    if now and later:
        try:
            alone = mapkit.edit_map(folder, [dict(c) for c in now], dry_run=True)[1]
        except ValueError:
            alone = True
        if alone:  # what may save leans on what must wait: it all waits
            now, later = [], list(zip(changes, kinds))
    if dry_run:
        return [*done, f"checked, nothing written (dry run): {len(now)} would save, {len(later)} would wait (approve: {setting})"]
    out = []
    if now:
        saved, new = save(folder, [dict(c) for c in now])
        if new:
            return ["nothing written; these changes would add problems:", *new]
        for c in now:
            log(folder, "saved", change=c)
        out += [f"saved: {line}" for line in saved]
    if later:
        entries = queue(folder)
        n = max((e["id"] for e in entries), default=0)
        for c, k in later:
            n += 1
            note = hold if hold and "set" in c else {}
            if not note and str(c.get("set")) in held:
                note = {"why": held[str(c["set"])]}
            entries.append({"id": n, "kind": k, "change": c, **note})
            log(folder, "queued", id=n, kind=k, change=c)
            out.append(f"waiting for the user ({n}, {note.get('why') or WHY[k]}): {describe(c)}")
        keep_queue(folder, entries)
        out.append("These are now waiting; do not send them again. Tell the user to approve them in Review.")
    return already + out or ["nothing to change"]


def describe(change):
    key = next(iter(change), "")
    rest = ", ".join(f"{k}: {v}" for k, v in change.items() if k not in (key, "evidence", "add_evidence"))
    return f"{key.replace('_', ' ')} {change.get(key)}" + (f" ({rest})" if rest else "")


def decide(folder, which, yes, who=None):
    """Approve or reject waiting changes: WHICH is an id or 'all'. Approvals apply together. WHO says where a person
    did it; without one nothing is learned from it, as an agent can run commands too."""
    entries = queue(folder)
    chosen = entries if str(which) == "all" else [e for e in entries if str(e["id"]) == str(which)]
    if not chosen:
        raise ValueError(f"nothing waiting called {which}")
    saved_before = set(items_of(folder))      # an item saved some other way meanwhile is no longer being judged
    save_id = None
    if yes:
        try:
            links = linking(mapkit.build(folder), entries)
            _, new = save(folder, reshape.in_order([dict(e["change"]) for e in chosen], links))
        except ValueError as e:
            new = [str(e)]
        if new:
            raise ValueError("cannot apply (it may depend on another waiting change): " + "; ".join(new))
        save_id = digest((Path(folder) / "map.yaml").read_text())
    for e in chosen:
        log(folder, "approved" if yes else "rejected", id=e["id"], kind=e["kind"], change=e["change"])
        if who and e.get("same") and str(e["change"].get("set")) not in saved_before:
            same.label(folder, e["same"], False if yes else None, "approved as a new item" if yes else "rejected",
                       who, str(which) == "all", save_id)
    decided = {e["id"] for e in chosen}
    keep_queue(folder, [e for e in queue(folder) if e["id"] not in decided])     # read again: saving may change it
    return len(chosen)


def same_as(folder, which, who=None):
    """The user says a held new item is the one it was held against: its evidence goes to that item, and the rest of
    what was proposed is dropped. Returns what was done."""
    entries = queue(folder)
    entry = next((e for e in entries if str(e["id"]) == str(which) and e.get("same")), None)
    if not entry:
        raise ValueError(f"nothing waiting called {which} that may be the same as another item")
    change, other = entry["change"], entry["same"]["item"]
    if other not in items_of(folder):
        raise ValueError(f"{other} is not saved yet: approve it first")
    quotes = mapkit.many(change.get("evidence")) + mapkit.many(change.get("add_evidence"))
    save_id = None
    if quotes:
        _, new = save(folder, [{"set": other, "add_evidence": quotes}])
        if new:
            raise ValueError("cannot apply: " + "; ".join(new))
        save_id = digest((Path(folder) / "map.yaml").read_text())
    log(folder, "merged", id=entry["id"], kind=entry["kind"], change=change, into=other)
    if who:
        same.label(folder, entry["same"], True, "said it is the same", who, save=save_id)
    keep_queue(folder, [e for e in queue(folder) if e["id"] != entry["id"]])      # read again: saving may change it
    dropped = [f"{k}: {v}" for k, v in change.items() if k not in ("set", "type", "evidence", "add_evidence")]
    return (f"{change['set']} is {other}: its evidence went there"
            + (f"; not carried over: {', '.join(dropped)}" if dropped else ""))


def undo(folder):
    """Put the map back as it was before the last save, unless something else has changed it since."""
    history = Path(folder) / ".mapkit" / "history"
    last = max(history.glob("*.json"), key=lambda p: int(p.stem), default=None)
    if not last:
        raise ValueError("nothing to undo")
    record, path = json.loads(last.read_text()), Path(folder) / "map.yaml"
    if digest(path.read_text()) != record["after"]:
        raise ValueError("the map has changed since that save, outside this history; not undone")
    path.write_text(record["before"])
    followed = record.get("queue") or []            # what waited goes back to the names it had
    if followed:
        keep_queue(folder, [next((was for now, was in followed if now == e), e) for e in queue(folder)])
    last.unlink()
    same.retract(folder, record["after"])      # an answer that was undone is no longer an answer
    log(folder, "undone", done=record["done"])
    import graph
    graph.export(folder)
    return record["done"]

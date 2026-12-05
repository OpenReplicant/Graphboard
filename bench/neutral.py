"""Score a memory system on memory.yaml without asking it to have any one system's habits.

A state is {"entities": {key: {"name", "text", "now"}}, "facts": [{"a", "b", "text", "current"}]}: `text` is everything
held about an entity, `now` what is held as true now. Type names, link names, link direction and replies are not
scored here. Asking instead of guessing counts only as leaving the memory unchanged."""

import re

SPEAKER = {"user", "theuser", "speaker"}   # a node for whoever is talking is not counted as a new thing


def squash(text):
    return re.sub(r"[^a-z0-9]+", "", str(text).lower())


def named(entity, names):
    return any(squash(n) in squash(entity["name"]) for n in names)


def facts_of(state, key):
    return [f for f in state["facts"] if f["current"] and key in (f["a"], f["b"])]


def neighbours(state, key):
    return {f["b"] if f["a"] == key else f["a"] for f in facts_of(state, key)}


def about(state, key, field="text"):
    return " ".join([state["entities"][key][field], *(f["text"] for f in facts_of(state, key))])


def joined(state, key, names):
    return any(k in state["entities"] and named(state["entities"][k], names) for k in neighbours(state, key))


def grade(case, before, after):
    want, wrong = case["expect"], []
    ents = after["entities"]
    new = {k for k in ents if k not in before["entities"] and squash(ents[k]["name"]) not in SPEAKER}
    held = {(f["a"], f["b"], f["text"]) for f in before["facts"] if f["current"]}
    now = {(f["a"], f["b"], f["text"]) for f in after["facts"] if f["current"]}
    texts = any(ents[k]["now"] != e["now"] for k, e in before["entities"].items() if k in ents)
    if (want.get("quiet") or want.get("asks")) and (new or now != held or texts or set(before["entities"]) - set(ents)):
        wrong.append("changed the memory")
    if "new" in want and not want["new"][0] <= len(new) <= want["new"][1]:
        wrong.append(f"{len(new)} new things, wanted {want['new'][0]} to {want['new'][1]}: "
                     + ", ".join(ents[k]["name"] for k in sorted(new)))
    for name in want.get("no_new", []):
        wrong += [f"a second entry for {name}: {ents[k]['name']}" for k in new if named(ents[k], [name])]
    for spec in want.get("items", []):
        label = "/".join(spec["is"])
        found = [k for k, e in ents.items() if named(e, spec["is"])
                 and (spec.get("new") is None or (k not in before["entities"]) == spec["new"])]
        if "gone_or_says" in spec:
            if found and not any(re.search(spec["gone_or_says"], about(after, k)) for k in found):
                wrong.append(f"{label}: neither removed nor marked")
            continue
        if not found:
            wrong.append(f"{label}: missing" + (" as a new thing" if spec.get("new") else ""))
            continue
        if "says" in spec and not any(
                re.search(spec["says"], about(after, k))
                or any(n in ents and re.search(spec["says"], about(after, n)) for n in neighbours(after, k)) for k in found):
            wrong.append(f"{label}: detail not kept")
        if "not_says" in spec and all(re.search(spec["not_says"], about(after, k, "now")) for k in found):
            wrong.append(f"{label}: old value still held as true")
        if "was" in spec and not any(re.search(spec["was"], " ".join(
                [after["entities"][k]["text"], *(f["text"] for f in after["facts"] if k in (f["a"], f["b"]))])) for k in found):
            wrong.append(f"{label}: what used to be true is gone")
        wrong += [f"{label}: not connected to {'/'.join(l['to'])}" for l in spec.get("links", [])
                  if not any(joined(after, k, l["to"]) for k in found)]
        wrong += [f"{label}: still connected to {'/'.join(l['to'])}" for l in spec.get("no_links", [])
                  if any(joined(after, k, l["to"]) for k in found)]
    if "relation_between" in want:
        a, b = want["relation_between"]
        if not any(joined(after, k, b) for k, e in ents.items() if named(e, a)):
            wrong.append(f"no connection between {a[0]} and {b[0]}")
    return wrong

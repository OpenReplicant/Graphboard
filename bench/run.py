#!/usr/bin/env -S uv run --script
# /// script
# requires-python = "==3.12.*"
# dependencies = ["pyyaml", "networkx==3.7", "rdflib==7.6.0", "mcp==2.3.0"]
# ///
"""Run the memory cases through the chat pipeline and score the maps that result.

    bench/run.py claude-haiku-5-5                    uses your Claude login (costs money)
    bench/run.py lmstudio/k2-horizon-3.7b --gateway http://127.0.0.1:8080/anthropic
    bench/run.py MODEL --only resolution --jobs 4 --label better-prompt

Each case gets a new map in a temporary folder with the setting `auto`, so what the model sends is what is scored.
Results go to bench/results/. One run per case: small differences between runs are noise."""

import argparse
import concurrent.futures
import json
import re
import sys
import tempfile
import time
from pathlib import Path

import yaml

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))
import approval  # noqa: E402
import chat      # noqa: E402
import local     # noqa: E402
import mapkit    # noqa: E402
import neutral   # noqa: E402

MACHINERY = ("slot", "port", "connection", "catalog", "parameter", "option")   # not types for ordinary memories


def cases(path=HERE / "memory.yaml"):
    return yaml.safe_load(Path(path).read_text())["cases"]


def prepare(root, case, model):
    """A new map holding the case's seed."""
    (Path(root) / local.CONFIG).write_text(yaml.safe_dump({"model": model}))
    folder = mapkit.new_client(root, "mind", pack=mapkit.GENERAL)
    info = yaml.safe_load((folder / "client.yaml").read_text())
    (folder / "client.yaml").write_text(yaml.safe_dump({**info, "web": False, "approve": "auto"}, sort_keys=False))
    seed = case.get("seed") or []
    if seed:
        known = set(mapkit.build(folder)["style"]["types"])
        changes = [{"define_type": t, "note": t} for t in sorted({s[1] for s in seed} - known)]
        changes += [{"set": s[0], "type": s[1], "title": s[2], "evidence": ["recalled | model | seeded for a test"], **s[3]} for s in seed]
        _, problems, _ = mapkit.edit_map(folder, changes)
        if problems:
            raise ValueError(f"{case['id']}: bad seed: {problems}")
    return folder


def snapshot(folder):
    return {i["id"]: i for i in mapkit.build(folder)["items"]}


def state(items):
    """The map in the neutral scorer's form."""
    past = lambda i: " ".join(f"{w['property']} {w['value']}" for w in i.get("was") or [])
    ents = {k: {"name": f"{k} {i['title']}", "text": f"{says(i)} {past(i)}", "now": says(i)} for k, i in items.items()}
    return {"entities": ents, "facts": [{"a": k, "b": t, "text": rel, "current": True} for k, i in items.items()
                                        for rel, to in i["rel"].items() for t in to if t in items]}


def words(item):
    return re.sub(r"[^a-z0-9]+", "", (item["id"] + " " + item["title"]).lower().replace(" ", ""))


def named(item, names):
    return any(re.sub(r"[^a-z0-9]+", "", n.lower()) in words(item) for n in names)


def says(item):
    return " ".join([item["title"], item["type"], item["id"].replace("-", " "),
                     *[f"{k} {v}" for k, v in (item.get("fields") or {}).items()]])


def linked(items, item, rel, to):
    return any(re.fullmatch(rel, r, re.I) and any(t in items and named(items[t], to) for t in targets)
               for r, targets in item["rel"].items())


def neighbours(items, item):
    """What is linked to or from ITEM: a detail kept on a part of it counts as kept."""
    out = {t for targets in item["rel"].values() for t in targets if t in items}
    return out | {k for k, other in items.items() if any(item["id"] in targets for targets in other["rel"].values())}


def grade(case, before, after, reply):
    """What is wrong with the result: a list of short complaints, empty if the case passes."""
    want, wrong = case["expect"], []
    new = [i for k, i in after.items() if k not in before]
    changed = new or set(before) - set(after) or any(after[k] != before[k] for k in before if k in after)
    if (want.get("quiet") or want.get("asks")) and changed:
        wrong.append("changed the map: " + ", ".join(i["id"] for i in new) if new else "changed the map")
    if want.get("asks") and "?" not in reply:
        wrong.append("did not ask")
    if "reply" in want and not re.search(want["reply"], reply):
        wrong.append("reply lacks what was asked")
    if "new" in want and not want["new"][0] <= len(new) <= want["new"][1]:
        wrong.append(f"{len(new)} new items, wanted {want['new'][0]} to {want['new'][1]}: {', '.join(i['id'] for i in new)}")
    for name in want.get("no_new", []):
        wrong += [f"a second item for {name}: {i['id']}" for i in new if named(i, [name])]
    wrong += [f"{i['id']} given the internal type {i['type']}" for i in new if i["type"] in MACHINERY]
    for spec in want.get("items", []):
        found = [i for i in after.values() if named(i, spec["is"]) and (spec.get("new") is None or (i["id"] not in before) == spec["new"])]
        label = "/".join(spec["is"])
        if "gone_or_says" in spec:
            if found and not any(re.search(spec["gone_or_says"], says(i)) for i in found):
                wrong.append(f"{label}: neither removed nor marked")
            continue
        if not found:
            wrong.append(f"{label}: missing" + (" as a new item" if spec.get("new") else ""))
            continue
        checks = [
            ("type", lambda i: re.search(spec["type"], i["type"], re.I), "wrong type " + found[0]["type"]),
            ("says", lambda i: re.search(spec["says"], says(i)) or any(
                re.search(spec["says"], says(after[k])) for k in neighbours(after, i)), "detail not kept"),
            ("not_says", lambda i: not re.search(spec["not_says"], says(i)), "old value still there"),
        ]
        wrong += [f"{label}: {why}" for key, ok, why in checks if key in spec and not any(ok(i) for i in found)]
        for link in spec.get("links", []):
            if not any(linked(after, i, link["rel"], link["to"]) for i in found):
                wrong.append(f"{label}: no {link['rel']} link to {'/'.join(link['to'])}")
        for link in spec.get("no_links", []):
            if any(linked(after, i, link["rel"], link["to"]) for i in found):
                wrong.append(f"{label}: still linked to {'/'.join(link['to'])}")
    if "relation_between" in want:
        a, b = want["relation_between"]
        if not any(linked(after, i, ".*", other) for one, other in ((a, b), (b, a)) for i in after.values() if named(i, one)):
            wrong.append(f"no link between {a[0]} and {b[0]}")
    return wrong


def run_case(case, model, patience):
    with tempfile.TemporaryDirectory() as root:
        folder = prepare(root, case, model)
        before = snapshot(folder)
        talk = chat.Chat(folder)
        talk.entries = [{"who": who, "text": text} for who, text in case.get("said", [])]
        start, mark = time.time(), len(talk.entries)
        talk.send(case["say"])
        while talk.busy and time.time() - start < patience:
            time.sleep(0.5)
        if talk.busy:
            talk.stop()
        time.sleep(1)
        said = talk.entries[mark:]
        after = snapshot(folder)
        replies = [e["text"] for e in said if e["who"] == "claude"]
        cost = sum(float(m[1]) for e in said if e["who"] == "cost" for m in [re.search(r"\$([\d.]+)", e["text"])] if m)
        errors = [e["text"][:200] for e in said if e["who"] == "error"]
        wrong = grade(case, before, after, replies[-1] if replies else "")
        if not replies:
            wrong.append("no reply")
        states = {"before": state(before), "after": state(after)}
        return {"id": case["id"], "kind": case["kind"], "passed": not wrong, "wrong": wrong,
                "neutral": neutral.grade(case, states["before"], states["after"]), "state": states, "seconds": round(time.time() - start, 1),
                "cost": cost, "calls": sum(e["who"] == "tool" and not e["text"].startswith("refused") for e in said),
                "refused": sum(e["who"] == "tool" and e["text"].startswith("refused") for e in said), "errors": errors,
                "reply": replies[-1][:400] if replies else "",
                "new": {k: {"type": i["type"], "title": i["title"], "rel": i["rel"], "fields": i.get("fields")}
                        for k, i in after.items() if before.get(k) != i}}


def report(rows):
    out, kinds = [], {}
    for r in rows:
        kinds.setdefault(r["kind"], []).append(r)
    for kind, group in kinds.items():
        out.append(f"  {kind:11} {sum(r['passed'] for r in group)}/{len(group)}")
    seconds = sorted(r["seconds"] for r in rows)
    if all("neutral" in r for r in rows):
        out.append(f"on the neutral score {sum(not r['neutral'] for r in rows)}/{len(rows)}")
    out.append(f"passed {sum(r['passed'] for r in rows)}/{len(rows)}; median {seconds[len(seconds) // 2]} s; "
               f"cost ${sum(r['cost'] for r in rows):.3f}; stopped or errored {sum(bool(r['errors']) for r in rows)}")
    return "\n".join(out)


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("model")
    p.add_argument("--gateway")
    p.add_argument("--only", nargs="+", help="kinds or case ids")
    p.add_argument("--jobs", type=int, default=1)
    p.add_argument("--patience", type=int, default=180)
    p.add_argument("--label")
    args = p.parse_args(argv)
    model = {"name": args.model, **({"gateway": args.gateway} if args.gateway else {})}
    chosen = [c for c in cases() if not args.only or {c["kind"], c["id"]} & set(args.only)]
    results = HERE / "results"
    results.mkdir(exist_ok=True)
    out = results / f"{mapkit.slugify(args.label or args.model)}-{time.strftime('%Y%m%d-%H%M%S')}.jsonl"
    rows = []
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for row in pool.map(lambda c: run_case(c, model, args.patience), chosen):
            rows.append(row)                     # each case is saved and shown as it finishes
            with out.open("a") as f:
                f.write(json.dumps(row, default=str) + "\n")
            print(f"{'pass' if row['passed'] else 'FAIL'} {row['id']} {row['seconds']} s", flush=True)
    for r in rows:
        if not r["passed"]:
            print(f"FAIL {r['id']}: {'; '.join(r['wrong'])}")
    print(report(rows))
    print(out)


if __name__ == "__main__":
    main()

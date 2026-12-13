#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml"]
# ///
"""The few items of a board that bear on a message. A module: on by default, and nothing in the board depends on it.

    recall(folder, message, said=[earlier turns], limit=20) -> {items: [{id, score, why, lines?}], total, method, note?}
    recall.py FOLDER MESSAGE            the same, as JSON
    recall.py FOLDER < request.json     {message, said, limit}

Words and links need no model and no service. Meaning is optional, from Cognee's server on this computer only (the
memory engine, S-246): the board is kept there as one dataset, one passage per item, and Cognee's vector search takes
up to NEAREST places. In ROOT/graphboard.yaml, which only the user writes:

    recall: false                                   # off: the memory lists the first items, as before
    recall: {cognee: http://127.0.0.1:8096}         # also: speaker / self (the user's and the mind's items)

The numbers below were set by hand on the tuning half of bench/recall.yaml, made-up cases."""

import hashlib
import json
import math
import os
import re
import sys
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

import yaml

import graphboard

LIMIT = 20
PARTIAL = 0.7                # what a word that only begins another is worth, against 1 for the word itself
HOP = 0.5                    # what a link passes on, per step
REACH = 2                    # steps
WINDOW = 2                   # source lines either side of a cited one
NEAREST = 5                  # at most this many places go to Cognee's search
ITEM = re.compile(r"(?m)^ITEM (\S+)$")
STOP = set("""a about again all also am an and any anyone anything are as at be been being but by can could day did do
does doing done for from get got had has have having he hello her here hey hi him his how i if in into is it its just
know like makes may me might mine much my no not now of off ok okay on one or our out please sense she should so some
somebody someone something than thank thanks that the their them then there these they thing think this those to today
tomorrow too up us very want wants was we were what when where which who whom why will with would yes yesterday you
your great good morning evening afternoon night tell call new before previously previous used past ago ever formerly
earlier history""".split())
FIRST = re.compile(r"\b(i|i'm|i've|i'd|i'll|me|my|mine|myself)\b", re.I)
SECOND = re.compile(r"\b(you|your|yours|yourself|you're)\b", re.I)
POINTING = re.compile(r"\b(it|its|he|him|his|she|her|they|them|their)\b", re.I)


def stem(word):
    for end in ("ing", "ed", "es", "s"):
        if word.endswith(end) and len(word) - len(end) >= 3 and not word.endswith("ss"):
            word = word[:-len(end)]
            break
    return word[:-1] if len(word) > 3 and word.endswith("e") else word


def split(text):
    """The words of TEXT, in order; ownedBy and cargo-bike are two words each."""
    return re.findall(r"[a-z0-9]+", re.sub(r"([a-z])([A-Z])", r"\1 \2", str(text)).lower())


def asked(text):
    """The words of a message worth looking for."""
    text = re.sub(r"['’](s|m|ve|re|ll|d|t)\b", "", str(text))
    return [stem(w) for w in split(text) if len(w) > 1 and w not in STOP]


def joined(words):
    """Neighbouring words run together, so that bandsaw finds band saw and life jackets finds lifejackets."""
    return {stem(a + b) for a, b in zip(words, words[1:]) if a not in STOP and b not in STOP}


def settings(folder):
    """The instance's recall settings, or None if it is turned off."""
    try:
        found = (yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}).get("recall", {})
    except FileNotFoundError:
        return {}
    except (OSError, yaml.YAMLError, AttributeError) as error:
        raise ValueError(f"graphboard.yaml: {error}")
    if found is False:
        return None
    if found not in (None, True) and not isinstance(found, dict):
        raise ValueError("graphboard.yaml: recall is false, or a mapping")
    found = found if isinstance(found, dict) else {}
    if found.get("embeddings"):
        raise ValueError("graphboard.yaml: recall.embeddings is gone; name Cognee's server instead (recall.cognee)")
    url = found.get("cognee")
    if url and urllib.parse.urlsplit(str(url)).hostname not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("graphboard.yaml: recall.cognee must be on this computer; what the board holds is sent to it")
    return found


def quotes(item):
    """The words ITEM's evidence quotes. What a model only recalled is not a quote."""
    return [e["quote"].strip().strip('"') for e in item["evidence"] if e["trust"] != "recalled"]


def beside(folder, item, files):
    """The lines next to those ITEM cites, from files in the board's own folder."""
    out = []
    for e in item["evidence"]:
        at = graphboard.CITED.match(e["source"])
        if not at:
            continue
        if at[1] not in files:
            path = (Path(folder) / at[1]).resolve()
            inside = path.is_relative_to(Path(folder).resolve()) and path.is_file()
            files[at[1]] = path.read_text(errors="replace").splitlines() if inside else []
        lines, first, last = files[at[1]], int(at[2]) - 1, int(at[3] or at[2])
        out += [l for l in lines[max(0, first - WINDOW):max(0, first)] + lines[last:last + WINDOW]
                if l.strip() and not l.startswith("#")]
    return out


def texts(folder, item, files):
    """Where an item's words are: [(is it what was written, words in order)]."""
    facts = [f"{k} {v}" for k, v in item["fields"].items()] + list(item["rel"])
    facts += [f"{w['property']} {w['value']}" for w in item.get("was") or []]
    return [*[(False, split(t)) for t in (item["title"], item["id"], item["type"], *facts)],
            *[(True, split(t)) for t in quotes(item) + beside(folder, item, files)]]


def index(folder, items):
    """Each item's words: stem -> is it found only in what was written."""
    out, files = {}, {}
    for item in items:
        found = {}
        for written, words in texts(folder, item, files):
            own = {stem(w) for w in words if len(w) > 1 and not (written and w in STOP)}
            for word in own | (set() if written else joined(words)):
                found[word] = written and found.get(word, True)
        out[item["id"]] = found
    return out


def match(word, found):
    """(how well WORD is among an item's words, whether only in what was written): whole, or as the start of one."""
    if word in found:
        return 1.0, found[word]
    if len(word) >= 5 and any(other.startswith(word) for other, written in found.items() if not written):
        return PARTIAL, False
    return 0.0, False


def by_words(words, held, share=1.0):
    """Score items on WORDS; rarer words count for more. Returns {id: (score, {labels})}."""
    out = {}
    for word in set(words):
        hits = {name: m for name, found in held.items() if (m := match(word, found))[0]}
        rare = math.log(1 + len(held) / (1 + len(hits)))
        for name, (quality, written) in hits.items():
            score, labels = out.get(name, (0, set()))
            out[name] = (score + share * quality * rare, labels | {"source" if written else "word"})
    return out


def links(items):
    """{id: [(other id, relation)]}, both ways."""
    known = {i["id"] for i in items}
    out = {i: [] for i in known}
    for a, relation, b in [(i["id"], r, t) for i in items for r, ts in i["rel"].items() for t in ts] + history(items):
        if a in known and b in known and a != b:
            out[a].append((b, relation))
            out[b].append((a, relation))
    return out


def history(items):
    """Links that no longer hold, from each item's was:. They count as links: what something was tied to still bears."""
    return [(i["id"], w["property"], t.strip()) for i in items for w in i.get("was") or [] for t in w["value"].split(",")]


def spread(scores, graph):
    """Pass part of a good score along links, so what is only reachable through a neighbour comes too. An item with
    many links passes less along each."""
    front = {n: s for n, (s, _) in scores.items()}
    gained = {}
    for _ in range(REACH):
        following = {}
        for name, score in front.items():
            for other, relation in graph[name]:
                passed = score * HOP / math.sqrt(max(1, len(graph[name]) / 4))
                if passed > gained.get(other, (0, ""))[0]:
                    gained[other] = (passed, f"{relation} {name}")
                    following[other] = passed
        front = following
    for name, (passed, why) in gained.items():
        score, labels = scores.get(name, (0, set()))
        scores[name] = (score + passed, labels | {"link: " + why})


def people(items, config):
    """(the user's item, the mind's own item), each an id or None: as set, or as the board shows."""
    user, own = config.get("speaker"), config.get("self")
    for i in items:
        role = " ".join([i["type"], *[str(v) for k, v in i["fields"].items() if k in ("role", "is")]]).lower()
        first = re.escape(i["title"].split()[0]) if i["title"].split() else "(?!)"
        said = " ".join(quotes(i))
        if not user and (i["id"] in ("me", "user") or re.search(r"\bthe user\b|\bmyself\b", role)
                         or re.search(rf"(?i)\b(my name is|i am|i'm|call me)\s+{first}\b(?!'s)", said)):
            user = i["id"]
        if not own and re.search(r"\bassistant\b|\bthe mind\b", role):
            own = i["id"]
    return user, own


def speakers(scores, message, items, config):
    """I and my mean the user; you and your mean the mind."""
    best = max((s for s, _ in scores.values()), default=0) or 1.0
    for name, said, why in zip(people(items, config), (FIRST, SECOND), ("the speaker", "the mind itself")):
        if name and said.search(message) and any(i["id"] == name for i in items):
            score, labels = scores.get(name, (0, set()))
            scores[name] = (max(score, 0.9 * best), labels | {why})


def followup(message, said, held):
    """"How old is it?" is about what was just said: look for the last turns' words too, for less."""
    if not said or not POINTING.search(message):
        return {}
    return by_words([w for turn in list(said)[-2:] for w in asked(turn)], held, share=0.7)


def described(item):
    """An item as one passage of text, for Cognee. Its first line names the item, so a passage found maps back."""
    facts = [f"{k}: {v}" for k, v in item["fields"].items()] + [f"{r} {' '.join(t)}" for r, t in item["rel"].items()]
    return f"ITEM {item['id']}\ntitle: {item['title']} | type: {item['type']}. {'; '.join(facts + quotes(item))}"[:1200]


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def send(url, body=None, method=None, form=None):
    """JSON from a server on this computer: no proxy, and no following it elsewhere. FORM: [(name, text)], sent as
    multipart/form-data. With COGNEE_API_KEY set (Cognee with access control on), it goes as X-Api-Key."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), Stay)
    headers, data = {"content-type": "application/json"}, body and json.dumps(body).encode()
    if form is not None:
        bound = "gb" + uuid.uuid4().hex
        data = b"".join(f'--{bound}\r\ncontent-disposition: form-data; name="{n}"\r\n\r\n{v}\r\n'.encode() for n, v in form)
        data += f"--{bound}--\r\n".encode()
        headers = {"content-type": f"multipart/form-data; boundary={bound}"}
    if os.environ.get("COGNEE_API_KEY"):
        headers["X-Api-Key"] = os.environ["COGNEE_API_KEY"]
    request = urllib.request.Request(url, data, headers, method=method)
    with opener.open(request, timeout=600) as reply:
        text = reply.read()
    return json.loads(text) if text.strip() else None


def dataset(folder):
    """The Cognee dataset that holds the board in FOLDER."""
    folder = Path(folder).resolve()
    return f"gb_{graphboard.slugify(folder.parent.name)}_{graphboard.slugify(folder.name)}"[:100]


def synced(folder, items, url):
    """Put the board's items in its Cognee dataset when they changed since the last time: the dataset is made again
    whole (one passage per item), then chunked and embedded with no model call (graphboard's index route)."""
    name = dataset(folder)
    passages = [described(i) for i in items]
    mark = hashlib.sha256("\n\0".join([url, name, *passages]).encode()).hexdigest()
    store = Path(folder) / ".graphboard" / "cognee-sync.json"
    try:
        if json.loads(store.read_text()).get("mark") == mark:
            return name
    except (OSError, ValueError, AttributeError):
        pass
    for found in send(url + "/api/v1/datasets") or []:
        if found.get("name") == name:
            send(f"{url}/api/v1/datasets/{found['id']}", method="DELETE")
    if passages:
        send(url + "/api/v1/add", form=[("datasetName", name), *[("raw_data", p) for p in passages]])
        send(url + "/graphboard/v1/index", {"dataset": name})
    store.parent.mkdir(parents=True, exist_ok=True)
    store.write_text(json.dumps({"mark": mark, "dataset": name}))
    return name


def nearest(folder, message, items, config):
    """[(likeness, item id)], nearest in meaning first, from Cognee's vector search over the board's passages."""
    url = str(config["cognee"]).rstrip("/")
    name = synced(folder, items, url)
    found = send(url + "/api/v1/search", {"search_type": "CHUNKS", "datasets": [name], "query": message,
                                          "top_k": NEAREST * 3, "only_context": True})
    known, out = {i["id"] for i in items}, []
    for passage in found if isinstance(found, list) else [found]:
        text = passage.get("text", "") if isinstance(passage, dict) else str(passage)
        for at in ITEM.finditer(text):
            if at[1] in known and at[1] not in [n for _, n in out]:
                out.append((round(1 - len(out) / (NEAREST * 3), 3), at[1]))
    return out


def merge(ranked, near, limit):
    """Words and meaning in turn, words first, until LIMIT; meaning takes at most NEAREST places."""
    out, near = [], [(n, s) for s, n in near[:NEAREST]]
    for k in range(max(len(ranked), len(near))):
        for source, why in ((ranked, None), (near, "near in meaning")):
            if k < len(source):
                name = source[k][0]
                found = next((e for e in out if e["id"] == name), None)
                if why and found:
                    found["why"].append(why)
                elif not found and len(out) < limit:
                    score, labels = source[k][1] if not why else (source[k][1], {why})
                    out.append({"id": name, "score": round(score, 3), "why": sorted(labels)})
    return out


def recall(folder, message, said=(), limit=LIMIT, data=None):
    """The items of the board in FOLDER that bear on MESSAGE, best first. SAID: earlier turns, as text, oldest first.
    Returns None if the module is off."""
    config = settings(folder)
    if config is None:
        return None
    folder, message = Path(folder), str(message)
    items = (data or graphboard.build(folder))["items"]
    held, words = index(folder, items), asked(message)
    words += sorted(joined(split(message)) - set(words))
    scores = by_words(words, held)
    for name, (score, labels) in followup(message, said, held).items():
        have, own = scores.get(name, (0, set()))
        scores[name] = (have + score, own | labels | {"said just before"})
    spread(scores, links(items))
    speakers(scores, message, items, config)
    ranked = sorted(scores.items(), key=lambda p: (-p[1][0], p[0]))
    out = {"total": len(items), "method": "words"}
    near = []
    if config.get("cognee") and items and asked(message):         # nothing to look for in "hi there"
        try:
            near = nearest(folder, message, items, config)
            out["method"] = "words+cognee"
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
            out["note"] = f"Cognee not used, words only: {graphboard.squash(error)[:150]}"
    out["items"] = merge(ranked, near, max(0, int(limit)))
    files, by = {}, {i["id"]: i for i in items}
    for entry in out["items"]:
        if "source" in entry["why"]:                              # found by what was written: send those lines along
            item, wanted = by[entry["id"]], set(words)
            lines = [l for l in quotes(item) + beside(folder, item, files) if wanted & {stem(w) for w in split(l)}]
            if lines:
                entry["lines"] = [graphboard.squash(l)[:200] for l in dict.fromkeys(lines)][:2]
    return out


def main(argv):
    if not 1 <= len(argv) <= 2:
        raise SystemExit(__doc__)
    try:
        request = {"message": argv[1]} if len(argv) == 2 else json.load(sys.stdin)
        if not (Path(argv[0]) / "client.yaml").is_file():
            raise ValueError(f"{argv[0]} is not a board folder (no client.yaml)")
        found = recall(argv[0], request["message"], request.get("said") or [], request.get("limit", LIMIT))
    except (ValueError, KeyError, TypeError, OSError) as error:
        print(json.dumps({"error": graphboard.squash(error)}))
        return 1
    print(json.dumps(found if found is not None else {"off": True}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

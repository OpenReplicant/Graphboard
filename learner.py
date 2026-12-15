"""The learner (S-255 step 5): the routine decisions a board's map needs, asked of Cascode's skills.

    learner: {adopt-term: http://127.0.0.1:8098, match-terms: http://127.0.0.1:8099}   # in ROOT/graphboard.yaml

Each skill is served by Cascode's decision service (`cascode serve --skill skills/learner/<name>`, POST
/v1/s1/decide), which answers with System 1 when it is confident, System 2 when not, and holds what neither is sure
of. The learner only asks and proposes; the board's approval setting decides what saves, as for any agent's edit.

- **same item or new**: same.py (the decision model asked before `remember` makes an item), calibrated on the
  person's answers.
- **which class** and **which relation** (skill adopt-term): for each of the board's own words with no term, the
  catalog terms nearest in meaning, from the board's ontologies, are put to the skill; its pick goes to the board as a
  define_type or define_relation with the term and how near it is (match). A held pick waits for the person.
- **does one term match another** (skill match-terms): a SKOS mapping property, or none, for two catalog terms
  (`graphboard.py learn match A B`), the line a bridge file takes.

What a person says of a proposal (approved or rejected in Review) goes back to the skill as the outcome of that
decision (POST /v1/s1/outcome, label_source human), which is what Cascode fits System 1's confidence on. When System 2
decided, its answer is sent as that decision's outcome too, labelled s2_audit (System 1 right if it answered the same):
a second source, fitted on its own (`cascode calibrate --source s2_audit`), never mixed with the person's.
CASCODE_TOKEN, when the services need one, is sent as a bearer token."""

import json
import os
import re
import urllib.parse
import urllib.request
from pathlib import Path

import yaml

import approval
import graphboard
import ontologies

SKILLS = ("adopt-term", "match-terms")
TOP = 15                # catalog terms put to the skill: the chosen one is among them for 67% of the packs' words
PREDICATES = {"exact_match": "skos:exactMatch", "close_match": "skos:closeMatch", "broad_match": "skos:broadMatch",
              "narrow_match": "skos:narrowMatch", "related_match": "skos:relatedMatch"}


def services(folder):
    """{skill: address} from the graphboard.yaml beside FOLDER; only this computer's addresses."""
    try:
        found = (yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}).get("learner") or {}
    except FileNotFoundError:
        return {}
    except (OSError, yaml.YAMLError, AttributeError) as error:
        raise ValueError(f"graphboard.yaml: {error}")
    out = {}
    for skill, url in (found.items() if isinstance(found, dict) else ()):
        if skill not in SKILLS:
            raise ValueError(f"graphboard.yaml: learner.{skill} is not one of {', '.join(SKILLS)}")
        if urllib.parse.urlsplit(str(url)).hostname not in ("127.0.0.1", "localhost", "::1"):
            raise ValueError(f"graphboard.yaml: learner.{skill} must be on this computer; what the board holds is sent to it")
        out[skill] = str(url).rstrip("/")
    return out


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def post(url, body):
    headers = {"content-type": "application/json"}
    if os.environ.get("CASCODE_TOKEN"):
        headers["authorization"] = "Bearer " + os.environ["CASCODE_TOKEN"]
    request = urllib.request.Request(url, json.dumps(body).encode(), headers)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), Stay)
    with opener.open(request, timeout=300) as reply:
        return json.load(reply)


def spaced(word):
    """roleIn -> role in; work_order -> work order."""
    return re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", str(word)).replace("_", " ").replace("-", " ").lower()


# Qwen3-Embedding, the catalog's embedder, wants a task on the query side; with it the chosen term is among the
# first 8 found for 58% of the packs' words, without it 32% (bench/terms.py, 2026-12-12).
INSTRUCT = "Instruct: Given a word a knowledge map uses for a {k}, retrieve the ontology {kind} that means the same\nQuery: "


def query(word, kind, note="", labels=None):
    """What the catalog is searched with for a word."""
    return (INSTRUCT.format(k="type of thing" if kind == "type" else "relation", kind="class" if kind == "type" else "property")
            + spaced(word) + (" (" + " / ".join(map(str, labels)) + ")" if labels else "") + (f": {note}" if note else ""))


def unnamed(data):
    """[(kind, word, spec)]: the board's words with no term ('type' or 'relation')."""
    style = data.get("style") or {}
    out = [("type", w, s) for w, s in (style.get("types") or {}).items() if not s.get("term")]
    terms = data.get("relation_terms") or {}
    return out + [("relation", w, {"labels": labels}) for w, labels in (style.get("relations") or {}).items()
                  if not terms.get(w)]


def examples(data, kind, word, n=5):
    if kind == "type":
        return [i["title"] for i in data["items"] if i["type"] == word][:n]
    titles = {i["id"]: i["title"] for i in data["items"]}
    return [f"{i['title']} {word} {titles.get(t, t)}" for i in data["items"]
            for t in (i.get("rel") or {}).get(word, ())][:n]


def candidates(query, kind, only, folder, top=TOP):
    """The catalog terms nearest QUERY, as the skill's observer reads them."""
    hits = ontologies.search(query, "class" if kind == "type" else "property", list(only), top, folder)
    keep = ("label", "definition", "notes", "examples", "parents", "domain", "range")
    return [{"term": h["name"], **{k: h[k] for k in keep if h.get(k)}} for h in hits or []]


def situation(word, kind, note="", labels=None, found=(), shown=(), pack=""):
    """The raw request adopt-term's observer reads."""
    return {"word": word, "kind": kind, **({"note": note} if note else {}),
            **({"labels": list(labels)} if labels else {}), **({"examples": list(shown)} if shown else {}),
            **({"pack": pack} if pack else {}), "terms": list(found)}


def audited(url, got):
    """When System 2 decided, its answer is the outcome of System 1's, labelled s2_audit. Best effort: the decision
    stands without it."""
    if got.get("actor") == "s2" and got.get("status") == "decided" and got.get("episode_id"):
        try:
            post(url + "/v1/s1/outcome", {"episode_id": got["episode_id"], "label_source": "s2_audit",
                                          "correct": {"action": got.get("action"), "params": got.get("params") or {}}})
        except (OSError, ValueError):
            pass
    return got


def ask(url, raw, group=""):
    return audited(url, post(url + "/v1/s1/decide", {"raw": raw, "group": group,
                                                     "situation": f"{raw.get('kind')} {raw.get('word')!r}" if "word" in raw else ""}))


def proposal(word, kind, got):
    """The change a decision proposes, or None (none_fits, or no pick)."""
    action, params = got.get("action"), got.get("params") or {}
    if action not in ("adopt", "adopt_reversed") or not params.get("term"):
        return None
    term = str(params["term"])
    if action == "adopt_reversed":
        if kind != "relation":
            return None
        term = "^" + term
    match = str(params.get("match") or "exact")
    return {f"define_{kind}": word, "term": term, **({"match": match} if match != "exact" else {})}


def learn(folder, dry_run=False, agent="learner"):
    """Ask adopt-term about each of FOLDER's words with no term, and propose what it picks. Returns lines."""
    folder = Path(folder).resolve()
    url = services(folder).get("adopt-term")
    if not url:
        return ["the learner is off: graphboard.yaml names no learner.adopt-term service"]
    data = graphboard.build(folder)
    words = unnamed(data)
    if not words:
        return ["every word of this board names a catalog term"]
    out = []
    for kind, word, spec in words:
        found = candidates(query(word, kind, spec.get("note", ""), spec.get("labels")), kind, data.get("ontologies") or [], folder)
        raw = situation(word, kind, spec.get("note", ""), spec.get("labels"), found,
                        examples(data, kind, word), data.get("pack", ""))
        got = ask(url, raw, group=folder.name)
        change = proposal(word, kind, got)
        who = got.get("actor") or "nobody"
        if change is None:
            out.append(f"{word}: no term yet ({got.get('action') or 'no pick'}, {got.get('status')}, by {who})")
            continue
        held = got.get("status") != "decided"
        hold = {"learned": {"skill": "adopt-term", "episode_id": got.get("episode_id"), "actor": who},
                "why": "the learner is unsure of this term" if held else "the learner picked this term"}
        lines = approval.submit(folder, [change], dry_run=dry_run, setting="review" if held else None, hold=hold,
                                agent=agent, activity="learn")
        out += [f"{word}: {change['term']} ({change.get('match', 'exact')}, by {who}"
                + (", unsure" if held else "") + ")", *("  " + line for line in lines)]
    return out


def told(folder, learned, yes):
    """A person approved (YES) or rejected a proposal the learner made: the outcome of its decision. Best effort."""
    url = services(folder).get(learned.get("skill"))
    if not url or not learned.get("episode_id"):
        return None
    try:
        return post(url + "/v1/s1/outcome", {"episode_id": learned["episode_id"], "label_source": "human",
                                             "feedback": "accept" if yes else "reject",
                                             "label": "optimal" if yes else "wrong"})
    except (OSError, ValueError):
        return None


def describe(term, folder):
    """A catalog term as match-terms' observer reads it: {term, label, definition, notes, examples, parents}."""
    prefix, _, local = term.partition(":")
    for hit in ontologies.search(spaced(local), None, [prefix], 20, folder) or []:
        if hit.get("name") == term:
            return {"term": term, **{k: hit[k] for k in ("label", "definition", "notes", "examples", "parents")
                                     if hit.get(k)}}
    return {"term": term}


def match(a, b, folder):
    """How catalog term A matches B: (Turtle line or None, the decision)."""
    url = services(folder).get("match-terms")
    if not url:
        raise ValueError("the learner is off: graphboard.yaml names no learner.match-terms service")
    got = audited(url, post(url + "/v1/s1/decide", {"raw": {"a": describe(a, folder), "b": describe(b, folder)},
                                                    "situation": f"{a} and {b}"}))
    predicate = PREDICATES.get(got.get("action"))
    return (f"{a} {predicate} {b} ." if predicate else None), got

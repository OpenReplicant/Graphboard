#!/usr/bin/env python3
"""Text to a proposed list of changes, without a language model writing the board. Stages, each usable alone:

    split       a file into lines that keep their numbers (so every quote can be checked)
    candidates  spans that might be things: capitalised runs, **bold**, table first cells, a parenthesis's head
    questions   made from the board's own types (and relations): "is `words`, as used in `message`, <the type's meaning>?"
    propose     (optional) GLiNER reads each line and names spans with a type and a score; above its line the type is kept
    decide      the rest, and any candidate it did not cover: a decision model on this machine answers each, as a probability; calibrate.py's lines turn it into
                yes / no / ask. Yes and ask are kept; what the model is unsure of is left for a person or a model to settle
    changes     the list for `graphboard.py edit`: one item per span with its best type, quoting the line it came from

    ./extract.py FOLDER material/overview.md [--decider http://127.0.0.1:8092] [--relations] [--out FILE]

Nothing is written to the board; the changes go to FOLDER/.graphboard/extracted.yaml and a count of what was decided is
printed. Without --decider it lists the questions it would ask. The shipped lines (0.9 / 0.1) are not calibrated:
every answer is logged to FOLDER/.graphboard/extract.jsonl so `calibrate` can set them. Gaps: lists written as "a, b or c"
and lower-case things are not found as candidates yet, and a candidate is judged on its own line only."""

import argparse
import re
import sys
from pathlib import Path

import yaml

import calibrate
import graphboard
import same

KIND, WORDING_ID = "type-of", "type-1"
YES, NO = 0.90, 0.10                   # shipped lines, not calibrated
GATE_KIND, GATE_ID, GATE_LINE = "worth-mapping", "gate-1", 0.65    # below it a span is dropped without more questions
TIER_KIND, TIER_ID, TIER_LINE = "gliner-type", "gl-1", 0.95    # the first tier's own line, per label set: this one is a
# starting point (Re-DocRED's person / organisation / location gave 0.944 for 5% error), not fitted to other labels
GATE = ("Is `words`, as used in `message`, a specific thing this business has, does or works with, such as a person, "
        "team, role, supplier, product, material, tool, document, step or rule? Answer no if it is a general word, a "
        "time, an amount or a vague phrase.")
SKIP = {"we", "our", "the", "a", "an", "i", "my", "it", "they", "this", "that", "there", "and", "or", "but", "if",
        "when", "what", "who", "how", "so", "no", "yes", "not", "some", "about", "after", "before", "all", "each"}
DAYS = {"monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "april", "may", "june", "july", "august", "september", "october", "november", "december"}
MARGIN = 0.15                          # the best type must beat the next by this much, or a person is asked
CAPS = re.compile(r"\b(?:\d+\s+)?[A-Z][\w'’–-]*(?:\s+(?:(?:of|the|and|on|for|in|de|von|van)\s+)?[A-Z][\w'’–-]*)*")


def tidy(span):
    """A span as a name: no leading the/a/an, no trailing possessive, no stray punctuation."""
    span = re.sub(r"^(?:the|a|an)\s+", "", span.strip(" ;|,.:()\"'"), flags=re.I)
    span = re.sub(r"\s*['’]s?$", "", span)
    return span.strip(" ;|,.:()\"'")


def split(path):
    """[(line number, text)] for the non-empty lines of PATH, lightly cleaned (the quote is taken from the original)."""
    return [(n, t) for n, t in enumerate(Path(path).read_text(errors="replace").splitlines(), 1) if t.strip()]


def plain(line):
    return re.sub(r"^\s*(?:[-*+]\s+|#+\s+|\d+[.)]\s+)", "", line).strip()


def candidates(line, known=()):
    """The spans in LINE that might name a thing, longest first, each once. KNOWN: titles the board already holds."""
    text = plain(line)
    found = {}
    if "|" in text and not re.fullmatch(r"[\s|:-]+", text):
        cells = [c.strip() for c in text.strip("|").split("|")]
        if cells and cells[0] and cells[0].lower() not in ("team", "name", "item"):
            found[cells[0]] = "cell"
    for m in re.finditer(r"\*\*(.+?)\*\*", text):
        found[m[1].strip()] = "bold"
    for m in re.finditer(r"\(([A-Za-z][A-Za-z ]{2,30}?)\s*[:,)]", text):
        found[m[1].strip()] = "parenthesis"
    start = True
    for m in CAPS.finditer(text):
        span = m[0].strip()
        first = m.start() == 0 or text[:m.start()].rstrip().endswith((".", ":", "|", "*"))
        for part in re.split(r"\s+and\s+", span):
            words = part.split()
            if part.lower() in DAYS or (len(words) == 1 and (part.lower() in SKIP or (first and len(span.split()) == 1))):
                continue
            found.setdefault(part, "capitalised")
    for title in known:
        if title.lower() in text.lower():
            found.setdefault(title, "known")
    tidy_found = {}
    for span, how in found.items():
        span = tidy(span)
        if span and span.lower() not in SKIP:
            tidy_found.setdefault(span, how)
    return sorted(tidy_found, key=lambda s: (-len(s), s))



_NLP = {}


def prose(line):
    """A line as running text for a model: markup and table bars removed."""
    return re.sub(r"\s*\|\s*", " ; ", plain(line)).strip(" ;")


def gliner_proposer(model_id="urchade/gliner_large-v2.1", floor=0.3):
    """The first tier (optional; install gliner in .venv-extract): propose(texts, labels) -> per text, [(span, label,
    score)], best first, one per span. GLiNER reads each line once on the CPU and returns spans with a type from LABELS.
    On a machine with an expired Hugging Face token set HF_HUB_DISABLE_IMPLICIT_TOKEN=1 to download a public model."""
    from gliner import GLiNER
    model = GLiNER.from_pretrained(model_id)

    def propose(texts, labels):
        out = []
        for text in texts:
            seen = {}
            for p in model.predict_entities(prose(text), list(labels), threshold=floor):
                span = tidy(p["text"])
                if span and (span.lower() not in seen or p["score"] > seen[span.lower()][2]):
                    seen[span.lower()] = (span, p["label"], float(p["score"]))
            out.append(sorted(seen.values(), key=lambda x: -x[2]))
        return out
    propose.model = model_id
    propose.gliner = model
    return propose


def spacy_candidates(lines, known=()):
    """Candidates by spaCy (optional; install it in .venv-extract and run with that python): entities and noun chunks,
    plus the board's own titles by an entity ruler. LINES: [text]. Returns one list of spans per line."""
    import spacy
    if "nlp" not in _NLP:
        nlp = spacy.load("en_core_web_sm", disable=["lemmatizer"])
        if known:
            nlp.add_pipe("entity_ruler", before="ner").add_patterns([{"label": "KNOWN", "pattern": t} for t in known])
        _NLP["nlp"] = nlp
    out = []
    for doc in _NLP["nlp"].pipe([prose(l) for l in lines], batch_size=64):
        found = {}
        for e in doc.ents:
            if e.label_ not in ("DATE", "TIME", "CARDINAL", "ORDINAL", "PERCENT", "MONEY", "QUANTITY"):
                found[e.text.strip()] = "entity"
        for c in doc.noun_chunks:
            words = [t for t in c if t.pos_ not in ("DET", "PRON", "NUM") and not t.is_punct]
            text = " ".join(t.text for t in words).strip(" ;")
            if text and text.lower() not in SKIP and text.lower() not in DAYS and len(text) > 2:
                found.setdefault(text, "chunk")
        tidied = {}
        for span in found:
            span = tidy(span)
            if span and span.lower() not in SKIP and span.lower() not in DAYS and len(span) > 2:
                tidied.setdefault(span, 1)
        out.append(sorted(tidied, key=lambda x: (-len(x), x)))
    return out


def both(lines, known=()):
    """The regex and spaCy candidates together, one list per line: they miss different things."""
    return [sorted(set(a) | set(b), key=lambda x: (-len(x), x)) for a, b in
            zip(spacy_candidates(lines, known), (candidates(l, known) for l in lines))]


def meanings(types, packs=graphboard.PACKS):
    """type -> what it means, for the questions: the type's note, else the comment of its class in the packs'
    vocabularies (their source's name dropped), else just its name."""
    comments = {}
    for f in Path(packs).glob("*/ontology/vocabulary.yaml"):
        for term in (yaml.safe_load(f.read_text()) or {}).get("terms") or []:
            if isinstance(term, dict) and term.get("iri") and term.get("comment"):
                text = re.sub(r"^[^:]{2,60}:\s*", "", str(term["comment"]))
                comments[term["iri"]] = re.split(r"\.\s", text)[0].rstrip(".")
    out = {}
    for name, spec in types.items():
        out[name] = str(spec.get("note") or comments.get(spec.get("term")) or f"a {name}")
    return out


def type_question(meaning):
    return f"Is `words`, as used in `message`, {meaning}? Answer no if it is something else."


def relation_question(label):
    return f"Does `message` say that `words` is {label.lower()} `other`? Answer no if it does not say so."


def asker(url):
    """ask(state, {name: instructions}) -> ({name: p}, the model's name): all of a span's questions in one request."""
    def ask(state, questions):
        import json, urllib.request
        body = {"model": "local", "state": state,
                "questions": {n: {"type": "noul", "instructions": q} for n, q in questions.items()}}
        request = urllib.request.Request(url + "/v1/systemone", json.dumps(body).encode(), {"content-type": "application/json"})
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=120) as reply:
            answer = json.load(reply)
        return {n: float(answer["answers"][n]["noul"]) for n in questions}, str(answer.get("model") or "")
    return ask


def slug(title):
    return re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")[:59] or "item"


def run(folder, file, ask=None, source="regex", propose=None, hidden=("event", "measure", "goal", "policy", "decision")):
    """Returns {changes, held, dropped, asked, questions, tier1}. Two tiers. PROPOSE (optional, see gliner_proposer)
    reads each line and names spans with a type and a score: at or above its line (TIER_LINE unless calibrated) the
    type is kept and nothing more is asked. Everything else, and any SOURCE candidate it did not cover, goes to ASK,
    the decision model: first the gate, then a question for each type. ASK(state, {name: words}) -> ({name: p}, model),
    or None: then only the questions are listed and the first tier's doubtful ones are held."""
    folder = Path(folder).resolve()
    data = graphboard.build(folder)
    types = {n: m for n, m in meanings(data["style"]["types"]).items() if n not in hidden}
    held_titles = {i["title"].lower(): i["id"] for i in data["items"]}
    known = [i["title"] for i in data["items"]]
    rel = Path(file).resolve().relative_to(folder).as_posix()
    log, lines = folder / ".graphboard" / "extract.jsonl", folder.parent / "extract-lines.yaml"
    result = {"changes": [], "held": [], "dropped": [], "asked": 0, "questions": [], "tier1": 0}
    done = set()
    rows = split(folder / rel)
    texts = [t for _, t in rows]
    first = propose(texts, list(types)) if propose else [[] for _ in texts]
    if source in (None, "none"):
        spans = [[] for _ in texts]
    else:
        spans = both(texts, known) if source == "both" else spacy_candidates(texts, known) if source == "spacy" else [candidates(t, known) for t in texts]
    tier_model = getattr(propose, "model", "gliner")
    tier_line, _ = calibrate.lines_for(lines, TIER_KIND, TIER_ID, tier_model, TIER_LINE, 0.0)

    def add(verdict, span, best, p, others, number, line, by):
        quote = line.strip().replace('"', "'")[:240]
        change = {"set": slug(span), "type": best, "title": span, "evidence": [f'inferred | {rel}:L{number} | "{quote}"'],
                  "_p": round(p, 2), "_others": others, "_by": by}
        (result["changes"] if verdict == "yes" else result["held"]).append(change)

    def gate(span, line, number, state, also=None):
        """The cheap question every span gets, whichever tier typed it: is it a thing worth an item at all? ALSO: one
        more question for the same request. Returns (passed, p of the extra answer or None)."""
        asked = {"gate": GATE, **({"also": also} if also else {})}
        g, gmodel = ask(state, asked)
        gate_line, _ = calibrate.lines_for(lines, GATE_KIND, GATE_ID, gmodel, GATE_LINE, 0.0)
        result["asked"] += len(asked)
        passed = g["gate"] >= gate_line
        calibrate.decided(log, GATE_KIND, GATE_ID, gmodel, state, g["gate"], gate_line, 0.0, "yes" if passed else "no",
                          span=span, file=rel, line=number)
        if not passed:
            result["dropped"].append({"span": span, "type": None, "p": round(g["gate"], 2), "line": number})
        return passed, g.get("also")

    for (number, line), proposed, extra in zip(rows, first, spans):
        todo = [(sp, lab, sc) for sp, lab, sc in proposed] + [(sp, None, None) for sp in extra
                                                             if sp.lower() not in {x[0].lower() for x in proposed}]
        for span, label, score in todo:
            if span.lower() in held_titles or span.lower() in done:
                continue
            done.add(span.lower())
            gated = False
            if label is not None:
                keep = score >= tier_line
                calibrate.decided(log, TIER_KIND, TIER_ID, tier_model, {"message": prose(line), "words": span, "type": label},
                                  score, tier_line, 0.0, "yes" if keep else "ask", span=span, file=rel, line=number)
                if keep and ask:                 # the decision model checks the first tier's type with one question
                    state = {"message": prose(line), "words": span}
                    passed, agree = gate(span, line, number, state, type_question(types[label]))
                    if not passed:
                        continue
                    above, _ = calibrate.lines_for(lines, KIND, WORDING_ID, "", YES, NO)
                    if agree is not None and agree > above:
                        result["tier1"] += 1
                        add("yes", span, label, min(score, agree), {}, number, line, "first tier, checked")
                        continue
                    gated = True                 # it disagreed: all the type questions below, the gate already passed
                elif keep:
                    result["tier1"] += 1
                    add("yes", span, label, score, {}, number, line, "first tier")
                    continue
                if not ask:
                    add("ask", span, label, score, {}, number, line, "first tier, unsure")
                    continue
            questions = {name: type_question(meaning) for name, meaning in types.items()}
            result["questions"] += [(span, n, q) for n, q in questions.items()]
            if not ask:
                continue
            state = {"message": prose(line), "words": span}
            if not gated and not gate(span, line, number, state)[0]:
                continue
            scores, model = ask(state, questions)
            result["asked"] += len(questions)
            best = max(scores, key=scores.get)
            above, below = calibrate.lines_for(lines, KIND, WORDING_ID, model, YES, NO)
            p = scores[best]
            rest = sorted(scores.values())[-2] if len(scores) > 1 else 0.0
            verdict = "yes" if p > above else "no" if p < below else "ask"
            if verdict == "yes" and p - rest < MARGIN:
                verdict = "ask"                            # two types fit about as well: a person picks
            calibrate.decided(log, KIND, WORDING_ID, model, {**state, "type": best}, p, above, below, verdict,
                              span=span, file=rel, line=number)
            others = {k: round(v, 2) for k, v in scores.items() if v > below and k != best}
            if verdict == "no":
                result["dropped"].append({"span": span, "type": best, "p": round(p, 2), "line": number, "others": others})
                continue
            add(verdict, span, best, p, others, number, line, "decision model")
    return result


def settings(folder):
    """The `extract:` block of ROOT/graphboard.yaml (which only the user writes): candidates, proposer, gliner_model, decider."""
    try:
        return (yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}).get("extract") or {}
    except (FileNotFoundError, OSError, yaml.YAMLError, AttributeError):
        return {}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("folder", type=Path)
    parser.add_argument("file", type=Path)
    parser.add_argument("--decider", help="a /v1/systemone server on this computer (or extract.decider in graphboard.yaml)")
    parser.add_argument("--candidates", choices=("none", "regex", "spacy", "both"))
    parser.add_argument("--proposer", choices=("none", "gliner"))
    parser.add_argument("--gliner-model")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    folder = args.folder.resolve()
    cfg = settings(folder)
    file = args.file if args.file.is_absolute() else folder / args.file
    decider = args.decider or cfg.get("decider")
    proposer = args.proposer or cfg.get("proposer") or "none"
    source = args.candidates or cfg.get("candidates") or ("none" if proposer == "gliner" else "regex")
    if decider and not str(decider).startswith(("http://127.0.0.1", "http://localhost")):
        print("the decider must be on this computer: the text is sent to it", file=sys.stderr)
        return 1
    propose = gliner_proposer(args.gliner_model or cfg.get("gliner_model") or "urchade/gliner_large-v2.1") if proposer == "gliner" else None
    result = run(folder, file, asker(str(decider).rstrip("/")) if decider else None, source, propose)
    if not decider and not propose:
        print(f"{len(result['questions'])} questions would be asked, for example:")
        for span, name, q in result["questions"][:4]:
            print(f"  [{span} as {name}] {q}")
        return 0
    out = args.out or folder / ".graphboard" / "extracted.yaml"
    out.parent.mkdir(exist_ok=True)
    clean = lambda cs: [{k: v for k, v in c.items() if not k.startswith("_")} for c in cs]
    out.write_text(yaml.safe_dump(clean(result["changes"]), sort_keys=False, allow_unicode=True))
    for d in result["dropped"]:
        print(f"  dropped: {d['span']} ({d['p']})")
    print(f"first tier kept {result['tier1']}; decision-model questions {result['asked']}; kept {len(result['changes'])}, "
          f"unsure {len(result['held'])}, dropped {len(result['dropped'])}")
    for c in result["held"]:
        print(f"  unsure ({c['_by']}): {c['title']} as {c['type']} {c['_p']} (also {c['_others']})")
    print(f"changes in {out}; check with: graphboard.py edit {folder} --dry-run {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

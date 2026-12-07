#!/usr/bin/env python3
"""Candidate recall on PET by source: how many gold spans does a proposed span overlap? (overlap, as pet_replay.)

    HF_HUB_DISABLE_IMPLICIT_TOKEN=1 .venv-extract/bin/python bench/pet_candidates.py bench/data/pet

Sources: GLiNER (from the records), spaCy noun chunks, spaCy verbs (the verb token), and the union. Also the number of
candidates per gold span (cost: each is one decider question) and recall by type. Needs only the sentence text, no gold."""
import json
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pet_replay


def main():
    d = Path(sys.argv[1])
    rows, spans = pet_replay.load(d)
    import spacy
    nlp = spacy.load("en_core_web_sm", disable=["lemmatizer", "ner"])
    texts = {}
    for r in rows:
        texts[r["id"].rsplit("#", 1)[0]] = r["text"]
    cands = {"gliner": defaultdict(set), "chunks": defaultdict(set), "verbs": defaultdict(set)}
    for r in rows:
        sent, (a, b) = r["span_ids"][0], r["span_ids"][1:]
        if r["proposed"]:
            cands["gliner"][sent].add((a, b))
    for sent, doc in zip(texts, nlp.pipe(texts.values(), batch_size=64)):
        for c in doc.noun_chunks:
            cands["chunks"][sent].add((c.start, c.end))
        for t in doc:
            if t.pos_ in ("VERB", "AUX") and t.dep_ != "aux":
                cands["verbs"][sent].add((t.i, t.i + 1))
    # spaCy tokenises differently from PET's pre-split tokens; PET text is already space-joined, so spaCy tokens differ only
    # around punctuation. Compare by character offsets to be safe.
    def chars(sent, spans_):
        words = texts[sent].split(" ")
        offs, pos = [], 0
        for w in words:
            offs.append((pos, pos + len(w))); pos += len(w) + 1
        return [(offs[a][0], offs[b - 1][1]) for a, b in spans_ if 0 <= a < b <= len(words)]
    docs = {s: nlp.make_doc(t) for s, t in texts.items()}
    def to_chars(sent, source):
        if source == "gliner":
            return chars(sent, cands["gliner"][sent])
        doc = nlp(texts[sent]) if False else None
        return None
    parsed = {s: d_ for s, d_ in zip(texts, nlp.pipe(texts.values(), batch_size=64))}
    char = {"gliner": defaultdict(list), "chunks": defaultdict(list), "verbs": defaultdict(list)}
    for sent in texts:
        char["gliner"][sent] = chars(sent, cands["gliner"][sent])
        doc = parsed[sent]
        char["chunks"][sent] = [(c.start_char, c.end_char) for c in doc.noun_chunks]
        char["verbs"][sent] = [(t.idx, t.idx + len(t.text)) for t in doc if t.pos_ in ("VERB", "AUX") and t.dep_ != "aux"]
    total = defaultdict(int); hit = defaultdict(lambda: defaultdict(int)); count = defaultdict(int)
    for sent, gs in spans.items():
        for a, b, t in gs:
            (x, y) = chars(sent, [(a, b)])[0]
            total[t] += 1
            for name, per in (("gliner", char["gliner"]), ("chunks", char["chunks"]), ("verbs", char["verbs"]),
                              ("chunks+verbs", {sent: char["chunks"][sent] + char["verbs"][sent]}),
                              ("all three", {sent: char["gliner"][sent] + char["chunks"][sent] + char["verbs"][sent]})):
                hit[name][t] += any(min(y, q) > max(x, p) for p, q in per.get(sent, []))
    for name in ("gliner", "chunks", "verbs", "chunks+verbs", "all three"):
        n = {"gliner": sum(len(v) for v in char["gliner"].values()), "chunks": sum(len(v) for v in char["chunks"].values()),
             "verbs": sum(len(v) for v in char["verbs"].values())}.get(name)
        if name == "chunks+verbs": n = sum(len(v) for v in char["chunks"].values()) + sum(len(v) for v in char["verbs"].values())
        if name == "all three": n = sum(len(v) for k in char for v in char[k].values())
        per = "  ".join(f"{t} {hit[name][t] / total[t]:.2f}" for t in total)
        print(f"{name:13} recall {sum(hit[name].values()) / sum(total.values()):.3f} ({per})  candidates {n} = {n / sum(total.values()):.2f} per gold span")


if __name__ == "__main__":
    main()

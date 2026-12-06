#!/usr/bin/env python3
"""GLiNER label styles on PET (Bellan et al., business process descriptions): does a definition in the label help?

    HF_HUB_DISABLE_IMPLICIT_TOKEN=1 .venv-extract/bin/python bench/pet_gliner.py PET-sentences.jsonl [--model ID]

PET-sentences.jsonl: one JSON object per sentence with "tokens" and "ner-tags" (IOB2), the fields of PET's
token-classification config. Gold: Actor, Activity and Activity Data spans (the other tags, gateways, conditions and
further specification, are not asked for). Predicted spans count only when they match the gold token span exactly and
have the same type. Three label styles are run on the same sentences: the name alone, a short gloss, and the guideline's
own kind of definition. Each is scored strictly (exact token span) and by overlap (a prediction sharing a token with a gold span of its type),
because PET's spans include determiners and a bare verb for an activity, which a zero-shot model will not copy.
Output: precision, recall and F1 for each type and overall."""

import argparse
import json
import sys
from pathlib import Path

TYPES = {"Actor": 0, "Activity": 1, "Activity Data": 2}
STYLES = {
    "name": ["actor", "activity", "activity data"],
    "gloss": ["actor: a person, role or department", "activity: a step that is carried out",
              "activity data: something an activity works on"],
    "definition": ["actor: a person, role, department or system that performs or takes part in a step of the process",
                   "activity: an action or step that is carried out in the process, usually a verb phrase",
                   "activity data: a document, object or piece of information that an activity creates, uses or changes"],
}


def spans(tags):
    """[(first token, last token + 1, type)] from IOB2 tags, for the three types only."""
    out, start, kind = [], None, None
    for i, tag in enumerate(list(tags) + ["O"]):
        label = tag[2:] if tag[:2] in ("B-", "I-") else None
        if start is not None and (tag[:2] != "I-" or label != kind):
            if kind in TYPES:
                out.append((start, i, kind))
            start = kind = None
        if tag[:2] == "B-":
            start, kind = i, label
    return out


def offsets(tokens):
    text, at = "", []
    for t in tokens:
        at.append((len(text), len(text) + len(t)))
        text += t + " "
    return text.rstrip(), at


def to_tokens(at, start, end):
    first = next((i for i, (a, b) in enumerate(at) if a <= start < b or a >= start), None)
    last = next((i for i, (a, b) in reversed(list(enumerate(at))) if a < end), None)
    return None if first is None or last is None or last < first else (first, last + 1)


def score(rows, predict):
    """predict(text, style) -> [{"start", "end", "label"}]. Returns {style: {type: [tp, fp, fn]}}."""
    result = {}
    for style, labels in STYLES.items():
        counts = {t: [0, 0, 0] for t in TYPES}
        loose = {t: [0, 0, 0] for t in TYPES}
        names = {l: t for l, t in zip(labels, TYPES)}
        for row in rows:
            text, at = offsets(row["tokens"])
            gold = set(spans(row["ner-tags"]))
            found = set()
            for p in predict(text, labels):
                ts = to_tokens(at, p["start"], p["end"])
                if ts and p["label"] in names:
                    found.add((ts[0], ts[1], names[p["label"]]))
            for t in TYPES:
                counts[t][0] += sum(1 for g in gold & found if g[2] == t)
                counts[t][1] += sum(1 for f in found - gold if f[2] == t)
                counts[t][2] += sum(1 for g in gold - found if g[2] == t)
                free = [f for f in found if f[2] == t]            # overlap: any shared token, each prediction once
                for g in (g for g in gold if g[2] == t):
                    hit = next((f for f in free if f[0] < g[1] and g[0] < f[1]), None)
                    if hit:
                        free.remove(hit)
                        loose[t][0] += 1
                    else:
                        loose[t][2] += 1
                loose[t][1] += len(free)
        result[style] = counts
        result[style + " (overlap)"] = loose
    return result


def prf(tp, fp, fn):
    p, r = tp / max(1, tp + fp), tp / max(1, tp + fn)
    return p, r, 2 * p * r / max(1e-9, p + r)


def report(result):
    for style, counts in result.items():
        total = [sum(c[i] for c in counts.values()) for i in range(3)]
        print(f"{style:11}", "  ".join(f"{t} P/R/F {'/'.join(f'{x:.2f}' for x in prf(*c))}" for t, c in counts.items()),
              f"  overall F {prf(*total)[2]:.2f}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("data", type=Path)
    parser.add_argument("--model", default="urchade/gliner_large-v2.1")
    parser.add_argument("--threshold", type=float, default=0.5)
    args = parser.parse_args(argv)
    rows = [json.loads(l) for l in args.data.read_text().splitlines() if l.strip()]
    from gliner import GLiNER
    model = GLiNER.from_pretrained(args.model)
    report(score(rows, lambda text, labels: model.predict_entities(text, labels, threshold=args.threshold)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

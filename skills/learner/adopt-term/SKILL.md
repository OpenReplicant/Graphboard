---
name: adopt-term
description: Pick the catalog term a board's word means (a class for a type, a property for a relation) from the
  terms a catalog search found, and how near the word is to it. Use when a board has a word with no term.
license: MIT
metadata:
  system1-spec: v0
  system1-manifest: system1.yaml
  author: cascode write_skill (graphboard learner)
  source: graphboard docs/ontology-catalogs-2026-12-12.md, step 5
---

# adopt-term

A board has a word of its own, a type of item or a relation between items, and the catalog search found the published terms nearest in meaning. Choose adopt with the one term the word means, and say how near it is: exact when the term means just what the word means, close when it is near enough to use, broad when the term is wider (the word is one kind of it), narrow when the term is narrower, related when it is only related. Prefer the nearest exact term; prefer a wider true term to a narrower wrong one. For a relation, the property must join the same kinds of thing; choose adopt_reversed when it reads from the other end (the word owned by, the property owns). Choose none_fits when no listed term is even broadly what the word means.

## When to use

graphboard's learner (learner.py) asks it for each word of a board with no catalog term, through `cascode serve --skill skills/learner/adopt-term`.

## Actions

| Action | Risk | What it does |
|---|---|---|
| `adopt` | write | the word means this term, as near as the match says |
| `adopt_reversed` | write | for a relation: the word means this property read from the other end (owned by: owns) |
| `none_fits` | read | no listed term fits; the word keeps no term for now |

When unsure, hand the decision over: System 2 decides, or a person.

---
name: match-terms
description: 'Say how two terms match, as SKOS''s mapping properties: exact, close, broad, narrow, related, or not at
  all. Use when two terms from different ontologies may mean the same, or for how near a board''s word is to the
  term adopt-term picked.'
license: MIT
metadata:
  system1-spec: v0
  system1-manifest: system1.yaml
  author: cascode write_skill (graphboard learner)
  source: graphboard docs/ontology-catalogs-2026-12-12.md, step 5
---

# match-terms

Two terms are shown with their definitions: A from a published ontology or a board's own word, B from a published ontology. Say how A matches B: exact_match when they mean the same and either can stand for the other; close_match when near enough to use one for the other in most cases; broad_match when B is wider than A (A is one kind of B); narrow_match when B is narrower than A; related_match when they are related but neither the same nor one a kind of the other; no_match otherwise.

## When to use

graphboard's learner asks it when a bridge between two ontologies is written (`graphboard.py learn match A B`), and after adopt-term picks a term for a board's word, for how near the word is to it.

## Actions

| Action | Risk | What it does |
|---|---|---|
| `exact_match` | write | A and B mean the same |
| `close_match` | write | A and B are near enough to use one for the other |
| `broad_match` | write | B is wider: A is one kind of B |
| `narrow_match` | write | B is narrower: B is one kind of A |
| `related_match` | write | related, but neither the same nor one a kind of the other |
| `no_match` | read | they do not match |

When unsure, hand the decision over: System 2 decides, or a person.

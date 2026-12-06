# Interface between mapkit and the Dual-Process Harness (proposal, 2026-12-06)

Status: a proposal, written after the owner saw that the two projects' work now lines up. Not built. The projects stay
separate and meet only through the contracts below (files and one HTTP wire), never by importing each other. Read from
the harness on 2026-12-06: `README.md`, `CLAUDE.md`, `s1-specs/architecture.md`, `modules.md`, the start of `plan.md`.
Not read: `contracts.md`, `s1pair/` code, the calibration module. Check those before building any row marked [check].

## The idea

mapkit is a blueprint made of **slots** (a place a part fits) and **catalogs** (what can fill each slot, with fit
judged by `compat.py`). The harness is a set of parts that fill them: a fast decision model, a calibrated gate, a
slower System 2, a sealed evaluator, a trace. Extraction is the first thing in mapkit that needs all of them, and it
is also an environment in the harness's sense (it is observed, acted on, and graded from outside).

## Slots

| Slot (mapkit) | Contract | mapkit today | Harness part | State |
|---|---|---|---|---|
| **proposer** | `propose(text, labels) -> [(span, label, score)]`, pure | spaCy, regex, GLiNER in `extract.py` | Observer (`observe(raw, goal, prev)`; candidates are the environment's obligation) | both have it, differently shaped [check] |
| **decider** | the wire: `POST /v1/systemone {model, state, questions} -> {answers, model}`, question types `noul`, `choice`, `score` | `same.py`, `extract.py` already speak it | Decider (`decide(state, questions)`; same wire, byte-compatible) | **already the same** |
| **lines** (gate + calibration) | a record per (kind, wording id, model): `yes_above`, `no_below`, the data it was fitted on and its error bound | `calibrate.py`, `ROOT/*-lines.yaml` | `s1pair/calibration/`, `calibration.json` bound to model, config and observer hashes, thresholds per risk | **duplicated** [check] |
| **escalation** (System 2) | a packet `{state, question, options, reason}` in, a choice out; `reason` typed: `gate`, `tie`, `low`, `disagree`, `novel` | the unsure queue (`approval.py`), no reason kept | System 2 (`respond(packet, skill_md)`), handoff reasons | mapkit lacks typed reasons |
| **actuator** | `execute(action, params)`, each action with a risk: `read`, `write`, `destructive` | `edit_map` and the approval kinds (add, change, inferred, ontology) | Actuator and action space (params must be enumerated, no free text) | maps cleanly: item titles come from the candidate list, types and relations from the ontology |
| **evaluator** | sealed: the agent cannot read gold, labels or held-out items; writes outcomes and labels | `bench/redocred*.py`, `bench/pet_gliner.py` | `s1pair/evaluator/`, `label` | harness is stricter |
| **trace** | one record per decision, with enough to label and refit it later | `calibrate.decided` lines in `.mapkit/*.jsonl` | `Step`/`Run` (c0) | different fields [check] |
| **knowledge** | query / assert / retract, with provenance | the map itself, over MCP (`find`, `recall`, `edit`) | the harness's missing Knowledge module | mapkit fills it |

So: the harness supplies decider, lines, escalation, evaluator and trace; mapkit supplies knowledge, actuator, and the
documents as an environment. The proposer lives wherever it is cheapest.

## mapkit as an environment (for the harness)

`observe()`: the current line or chunk, its candidates, the ontology's types and relations, the map items that might be
the same thing. `execute(action, params)`: `add_item(span, type)`, `set_type`, `link(a, relation, b)`, `hold(reason)`,
`merge`, `drop`. Candidates are enumerated, so every parameter is a choice and nothing is free text, which is what the
harness's action compiler needs. Risk: adds are `write`, merge and drop are `destructive`. The grader is a published
gold set (Re-DocRED, PET) that neither side can read at run time.

## What this changes in mapkit

1. **One calibration.** Whichever side owns it, the other reads its records. Until [check] says which is better, no new
   calibration code in either project.
2. **A `choice` question for types.** The wire already has it: one question over all types returns probabilities over
   them, instead of 13 yes/no questions. About 13 times fewer calls on the second tier. Untested: does the local
   decider answer `choice` well for ontology types?
3. **Typed reasons in the unsure queue** (`gate`, `tie`, `low`, `disagree`), so a person or System 2 sees why.
4. **The headline measure** becomes the harness's: second-tier calls per document over a stream of documents at fixed
   accuracy, with caching and nearest-past-case lookup in front of the decider (their cascade), not a one-off accuracy.
5. **Slots in the catalog.** `decider`, `proposer`, `lines`, `escalation`, `evaluator` are slots in `catalogs/seed`, each
   option listed with its ports, so `catalog_find` and `compat.py` answer "what can fill this?" the same way for
   models as for anything else.

## Decisions for the owner [D]

1. Wire and files only, no imports either way. (Assumed.)
2. Who owns calibration: the harness (more complete: risk levels, binding, dev/test discipline) with mapkit reading
   its records, or mapkit keeping a small one. Needs the check below.
3. Where the shared record formats live: a small neutral folder both projects copy from, or one project's `docs/`.
4. First slot to prove: lines (feed mapkit's decision log through the harness's calibration and compare with
   `calibrate.py`), or decider `choice` questions (cheapest, immediate).

## The first check

Read `contracts.md` and `s1pair/calibration/`, then run mapkit's `.mapkit/extract.jsonl` plus Re-DocRED gold labels
through the harness's fit, and see whether it finds the same lines as `calibrate.widest`. If it does, delete the
duplicate. If it does not, find out why before choosing.

## Added the same day: the standard, and a pack as a System 1 skill

The harness is also the measured test bed for an extension to the Agent Skills standard (`../system1-skills`, draft v0,
`docs/standard.md`, read sections 1-4 only). A skill there is a folder: `SKILL.md` (the markdown, which stays the
fallback and the statement of intent), `system1.yaml` (observers, policies, guards), `observers/`, `scripts/`, `tests/`,
`cases/` (recorded decisions to improve from), `episodes/`. An observer may be a typed `question` (`choice`, `yesno` or
`score`) with **one adapter per backend**: rules, nearest past cases, a classifier, a small model. Swapping a backend
touches no policy. The runner returns calls and the harness executes them; no match or a failure hands over to the
model. The draft says what the harness adds: confidence is not calibrated, no typed reason is given, `risk` is only a
note, nothing is sandboxed, nothing is sealed.

**mapkit already writes the markdown half.** `skills/map/SKILL.md` is an Agent Skill, and a pack's `guide.md` (a table of
type, what it means, its relations) is the instruction set an extractor needs. Distillation here means turning that
markdown plus the ontology into a System 1:

| The standard's part | In extraction |
|---|---|
| `SKILL.md` / `guide.md` | what the pack says each type means and what to look for |
| observer `question` (`choice` over types, `yesno` for the gate) | **generated from the pack**: `extract.type_question` already builds them from the ontology's own definitions |
| adapter per backend | `rules` (regex, spaCy ruler), `nearest cases` (past decided spans), a **classifier trained on cases (online learning)**, `gliner`, `decider` (the wire). `extract.py`'s two tiers are one arrangement of these |
| policy `add-item` with `contract.effects: [{tool: add_item, risk: write}]` | the actuator row above; merge and drop are `destructive` |
| `cases/` | `.mapkit/extract.jsonl` plus the label each unsure item gets from a person or System 2: the data every cheaper backend and the calibration learn from |
| promotion (section 9, never self-promoted) | lines and backends promoted only on cases they were not fitted on: what the Re-DocRED halves were a small version of |

So the interface is partly a **packaging format**: a mapkit pack compiles to a skill folder, the harness runs and gates
it, and what comes back (cases, labels, calibration records) lands in the folder and, as provenance, in the map.
mapkit's `extract.py` would then be one runner for such a skill, not a bespoke pipeline.

**Online learning** fits as backends that update from `cases/`: nearest cases get better with every confirmed span for
free (no training), and a small classifier head can be refit when enough labels arrive. Both are the cheap tiers the
harness's cascade puts in front of the decision model. How they are validated and promoted is the standard's section 9
and the harness's dev/test discipline, to be read before copying anything.

**Do not rebuild the catalog.** `../MetaSoar/catalog/` already lists options by role in Backstage entity form
(`roles`, `learning`, `choosing` (calibration, escalation gates, choosers), `decision-models`, `memory`, `reasoning`,
`models`), with `fills`, `state` (`in-use`, `built`, `downloaded`, `proposed`, `not-built`), `basis` (how the entry is
known: `measured-here` down to `general-knowledge-unchecked`) and `update` (online, batch, none). That is this project's
catalog-and-slot idea with an evidence grade. Not read beyond its README. Before adding any more options to
`catalogs/seed`, read it, and either consume it through its files or map our `recalled` / `inferred` / `stated` onto its
`basis`. The owner said earlier (2026-12-06) that dozens of better options were already catalogued there.

### Decision added
5. Does mapkit consume MetaSoar's catalog (files, read-only), or keep its own and map between them?

## The evaluator row is two slots: measure and judge (Morphogen)

Read 2026-12-06: `../Morphogen/README.md`, `BRIEF.md` (first page), and the harness `plan.md` sections 5 and 5a (which
says Morphogen "fills the judge role, and only that role", and that it fits "as it is", read but not yet tried).
Not read: Morphogen's code, `PLAN.md`, or its entity resolver.

| Slot | Does | Who fills it |
|---|---|---|
| **measure** | runs the work on cases the generator has not seen and returns scores and labels | the harness's evaluator; mapkit's `bench/` adapters for Re-DocRED and PET |
| **judge** | decides whether a change is really better and safe to keep, and writes an evidence log nobody can quietly edit | **Morphogen**: rules from the base commit, measurements outside the candidate, paired rounds and a sign test, a "still works" gate, a guard on the system around it |
| generate | proposes changes (a backend, a line, a wording, a pack edit) | the harness's distillation loop, GEPA, a coding agent; never the judge |
| objective | what "better" means | a person |

A change in mapkit is a Morphogen **cell**: `change` = the files it may touch (pack wording, `extract-lines.yaml`,
an adapter); `run` = extraction over held-out documents; `better` = decision-model calls per document lower, with
accuracy no worse than `max_regression`; `tests` = `./test.sh` and the skill's vectors; `in` = the skill. Morphogen
supplies a fresh random seed each round, and the measure supplies the score from a command it holds.

Limits, to settle before relying on it:
- Morphogen does not generate or choose targets. It completes the judge, not the loop.
- Held-out data wears out (plan §5): fine for generated environments, but Re-DocRED has a fixed dev set and PET has
  45 documents and no train split. Needs a verdict budget per held-out set, or fresh data.
- It takes rules from a **base commit**, so the work being judged must be committed; mapkit's current work is not.
- Never tried end to end. Its entity resolver overlaps `same.py`, and the prior resolution work noted in the project
  memory: not read, so check before touching either.

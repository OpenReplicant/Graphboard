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

## Second reading (2026-12-06): calibration, promotion, and Morphogen's whole role

Read this time: harness `s1pair/calibration/` (module docs, not the logic), `contracts.md` headings; standard sections 5
and 9; Morphogen `README.md`, `BRIEF.md`, `PLAN.md` (head and tail), `judge.py`, `request.py`, `optimize.py`
(module docs), `agents/`, `skills/morphogen/SKILL.md`, `demos/entity-resolution/README.md`. Not read: the code bodies, the
rest of the standard (sections 6-8, 10), `contracts.md` section 5 in full.

**Calibration (decision 2).** The harness's is the fuller one, with the same core (isotonic, Wilson): a record per risk
level, `bound_to` the model, config, observer and SKILL.md hashes, k-fold ECE, a choice between two raw scores by
held-out ECE, no threshold below a minimum of labels, and a `CalibratedGate` that applies it. It reads labelled runs
(traces plus `evaluator/labels.jsonl`). `calibrate.py` should become an adapter that writes those, not a second fit.
Still to do: map one `.mapkit/extract.jsonl` decision to a one-step trace and a label.

**A correction to our own numbers.** The standard's section 9 says: fix the plan before the evidence comes in, judge
once, and never check until a bound happens to pass. `calibrate.widest` scans cut-offs and reports the first that passes,
so its bound is in-sample and optimistic. The cross-fitted two-tier test (lines tuned on one half, scored on the other)
is the valid evidence; the `0.957 / 2.7%` figure is not. `principles.md` now says so.

**What risk bars imply.** The standard's proposal puts `write` at no more than 0.5% wrong takes. Our best type accuracy
is about 96% (about 4% wrong), so nothing extracted can write to the map unreviewed, which is what the approval queue
already does for `inferred` evidence. The bar is for a person to set per skill; it is not ours to loosen.

**Cases.** The standard records each decision with no outcome ("whoever knows them must add them"). `.mapkit/*.jsonl` plus
the labels from the approval queue (`calibrate.labelled`) are that, so no new store is needed.

### Morphogen as the whole external role

The owner is considering extending Morphogen from judge only to the whole external role (choose what to try, dispatch,
judge), which is what its own `BRIEF.md` first described. What is already there:
- a **selector** (`optimize.py`): a meta-optimizer over grid, random, hill-climb, anneal, Optuna and GEPA, with a bandit
  policy now and an LLM policy "planned, not built" that could also add optimizers to the catalog;
- an **agent surface**: an MCP server and a skill (`status`, `measure`, `judge`, probes, `tune`, the evidence log), a
  `worker` agent (one candidate per branch and worktree, never calls the judge) and a `reviewer` agent (reads the diff
  without the author's reasoning);
- a **request** document kept outside the repository (`kind: judge | change | probe | measure`), and an `autonomy`
  option for letting an agent merge a pass.

The harness plan put dispatch on the generate side because a party that chooses both the target and the measure drifts
toward where improvement is easy to show. Morphogen already blocks the measure half: `better` and the tests are part of
the cell on the base commit, changed only by a reviewed change, so a selector choosing among approved cells and
optimizers does not choose the measure. The whole role is consistent with that if the objective stays with a person.

Conditions, so that merging the roles does not bring Goodhart back one level up:
1. The selector may choose among cells and optimizers a person approved. It may not edit `morphogen.yaml` or add a
   measure; a new measure goes through the ratchet (a new cheat becomes a test, then a reviewed fix).
2. The generator never sees held-out data or the scorer's private answers (already enforced: default deny, base-commit
   rules, a private scorer directory).
3. A budget for verdicts. Each verdict leaks a little about the held-out set, and at p <= 0.01 per verdict, many judged
   candidates will pass by luck. Fresh seeds per round fix this only for generated inputs; fixed sets (Re-DocRED's dev
   set, PET's 45 documents) need a verdict budget or fresh data, and the standard's plan-first, judge-once rule applied.
4. The "selector earns its place" test in `BRIEF.md` (GEPA or a coding agent alone, behind the gate only, with the
   selector) has to show a gain, or the selector is cut by its own rule. Whether it has been run, I did not find.

On Goodhart: an external judge removes the tampering cases (edit the test, read the answers, keep a lucky run). It does
not remove a poor proxy (the measure is not what is wanted: a person's job), held-out wear-out, or multiple comparisons.
GEPA's own risk is selecting on a validation set it holds; behind the judge its inner score is "practice" and only the
held-out verdict counts, which `optimize.py` already says. So Morphogen turns the problem from silent into measured. It
does not end it.

**Reusable benchmark, noted:** Morphogen's entity-resolution demo scores on Abt-Buy with a held-out F1 (about 0.43 for its
baseline matchers). It is a demo cell, not a product module, and Abt-Buy is a published entity-resolution set that could
test `same.py`.

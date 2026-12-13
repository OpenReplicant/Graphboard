# Interface between graphboard and the Dual-Process Harness (proposal, 2026-12-06)

Status: a proposal, written after the owner saw that the two projects' work now lines up. Not built. The projects stay
separate and meet only through the contracts below (files and one HTTP wire), never by importing each other. Read from
the harness on 2026-12-06: `README.md`, `CLAUDE.md`, `s1-specs/architecture.md`, `modules.md`, the start of `plan.md`.
Not read: `contracts.md`, `cascode/` code, the calibration module. Check those before building any row marked [check].

## The idea

graphboard is a blueprint made of **slots** (a place a part fits) and **catalogs** (what can fill each slot, with fit
judged by `compat.py`). The harness is a set of parts that fill them: a fast decision model, a calibrated gate, a
slower System 2, a sealed evaluator, a trace. Extraction is the first thing in graphboard that needs all of them, and it
is also an environment in the harness's sense (it is observed, acted on, and graded from outside).

## Slots

> **Removed 2026-12-12** (Substrate S-246, S-247): `extract.py`, `policy/` and the extraction benches (`bench/pet_*`, `bench/redocred*`, `bench/against.py`) are gone. Extraction now runs in Cognee (`graphboard_cognee/extractor.py`, NuExtract under the quote rule). The measurements below stay as the record; the code is at `578221f`.

| Slot (graphboard) | Contract | graphboard today | Harness part | State |
|---|---|---|---|---|
| **proposer** | `propose(text, labels) -> [(span, label, score)]`, pure | spaCy, regex, GLiNER in `extract.py` | Observer (`observe(raw, goal, prev)`; candidates are the environment's obligation) | both have it, differently shaped [check] |
| **decider** | the wire: `POST /v1/systemone {model, state, questions} -> {answers, model}`, question types `noul`, `choice`, `score` | `same.py`, `extract.py` already speak it | Decider (`decide(state, questions)`; same wire, byte-compatible) | **already the same** |
| **lines** (gate + calibration) | a record per (kind, wording id, model): `yes_above`, `no_below`, the data it was fitted on and its error bound | `calibrate.py`, `ROOT/*-lines.yaml` | `cascode/calibration/`, `calibration.json` bound to model, config and observer hashes, thresholds per risk | the method is imported from Cascode (2026-12-09); the record and lines file stay graphboard's |
| **escalation** (System 2) | a packet `{state, question, options, reason}` in, a choice out; `reason` typed: `gate`, `tie`, `low`, `disagree`, `novel` | the unsure queue (`approval.py`), no reason kept | System 2 (`respond(packet, skill_md)`), handoff reasons | graphboard lacks typed reasons |
| **actuator** | `execute(action, params)`, each action with a risk: `read`, `write`, `destructive` | `edit_map` and the approval kinds (add, change, inferred, ontology) | Actuator and action space (params must be enumerated, no free text) | maps cleanly: item titles come from the candidate list, types and relations from the ontology |
| **evaluator** | sealed: the agent cannot read gold, labels or held-out items; writes outcomes and labels | `bench/redocred*.py`, `bench/pet_gliner.py` | `cascode/evaluator/`, `label` | harness is stricter |
| **trace** | one record per decision, with enough to label and refit it later | `calibrate.decided` lines in `.graphboard/*.jsonl` | `Step`/`Run` (c0) | different fields [check] |
| **knowledge** | query / assert / retract, with provenance | the board itself, over MCP (`find`, `recall`, `edit`) | the harness's missing Knowledge module | graphboard fills it |

So: the harness supplies decider, lines, escalation, evaluator and trace; graphboard supplies knowledge, actuator, and the
documents as an environment. The proposer lives wherever it is cheapest.

## graphboard as an environment (for the harness)

`observe()`: the current line or chunk, its candidates, the ontology's types and relations, the board items that might be
the same thing. `execute(action, params)`: `add_item(span, type)`, `set_type`, `link(a, relation, b)`, `hold(reason)`,
`merge`, `drop`. Candidates are enumerated, so every parameter is a choice and nothing is free text, which is what the
harness's action compiler needs. Risk: adds are `write`, merge and drop are `destructive`. The grader is a published
gold set (Re-DocRED, PET) that neither side can read at run time.

## What this changes in graphboard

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
2. Who owns calibration: the harness (more complete: risk levels, binding, dev/test discipline) with graphboard reading
   its records, or graphboard keeping a small one. Needs the check below.
3. Where the shared record formats live: a small neutral folder both projects copy from, or one project's `docs/`.
4. First slot to prove: lines (feed graphboard's decision log through the harness's calibration and compare with
   `calibrate.py`), or decider `choice` questions (cheapest, immediate).

## The first check

Read `contracts.md` and `cascode/calibration/`, then run graphboard's `.graphboard/extract.jsonl` plus Re-DocRED gold labels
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

**graphboard already writes the markdown half.** `skills/map/SKILL.md` is an Agent Skill, and a pack's `guide.md` (a table of
type, what it means, its relations) is the instruction set an extractor needs. Distillation here means turning that
markdown plus the ontology into a System 1:

| The standard's part | In extraction |
|---|---|
| `SKILL.md` / `guide.md` | what the pack says each type means and what to look for |
| observer `question` (`choice` over types, `yesno` for the gate) | **generated from the pack**: `extract.type_question` already builds them from the ontology's own definitions |
| adapter per backend | `rules` (regex, spaCy ruler), `nearest cases` (past decided spans), a **classifier trained on cases (online learning)**, `gliner`, `decider` (the wire). `extract.py`'s two tiers are one arrangement of these |
| policy `add-item` with `contract.effects: [{tool: add_item, risk: write}]` | the actuator row above; merge and drop are `destructive` |
| `cases/` | `.graphboard/extract.jsonl` plus the label each unsure item gets from a person or System 2: the data every cheaper backend and the calibration learn from |
| promotion (section 9, never self-promoted) | lines and backends promoted only on cases they were not fitted on: what the Re-DocRED halves were a small version of |

So the interface is partly a **packaging format**: a graphboard pack compiles to a skill folder, the harness runs and gates
it, and what comes back (cases, labels, calibration records) lands in the folder and, as provenance, in the board.
graphboard's `extract.py` would then be one runner for such a skill, not a bespoke pipeline.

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
5. Does graphboard consume MetaSoar's catalog (files, read-only), or keep its own and map between them?

## The evaluator row is two slots: measure and judge (Morphogen)

Read 2026-12-06: `../Morphogen/README.md`, `BRIEF.md` (first page), and the harness `plan.md` sections 5 and 5a (which
says Morphogen "fills the judge role, and only that role", and that it fits "as it is", read but not yet tried).
Not read: Morphogen's code, `PLAN.md`, or its entity resolver.

| Slot | Does | Who fills it |
|---|---|---|
| **measure** | runs the work on cases the generator has not seen and returns scores and labels | the harness's evaluator; graphboard's `bench/` adapters for Re-DocRED and PET |
| **judge** | decides whether a change is really better and safe to keep, and writes an evidence log nobody can quietly edit | **Morphogen**: rules from the base commit, measurements outside the candidate, paired rounds and a sign test, a "still works" gate, a guard on the system around it |
| generate | proposes changes (a backend, a line, a wording, a pack edit) | the harness's distillation loop, GEPA, a coding agent; never the judge |
| objective | what "better" means | a person |

A change in graphboard is a Morphogen **cell**: `change` = the files it may touch (pack wording, `extract-lines.yaml`,
an adapter); `run` = extraction over held-out documents; `better` = decision-model calls per document lower, with
accuracy no worse than `max_regression`; `tests` = `./test.sh` and the skill's vectors; `in` = the skill. Morphogen
supplies a fresh random seed each round, and the measure supplies the score from a command it holds.

Limits, to settle before relying on it:
- Morphogen does not generate or choose targets. It completes the judge, not the loop.
- Held-out data wears out (plan §5): fine for generated environments, but Re-DocRED has a fixed dev set and PET has
  45 documents and no train split. Needs a verdict budget per held-out set, or fresh data.
- It takes rules from a **base commit**, so the work being judged must be committed; graphboard's current work is not.
- Never tried end to end. Its entity resolver overlaps `same.py`, and the prior resolution work noted in the project
  memory: not read, so check before touching either.

## Second reading (2026-12-06): calibration, promotion, and Morphogen's whole role

Read this time: harness `cascode/calibration/` (module docs, not the logic), `contracts.md` headings; standard sections 5
and 9; Morphogen `README.md`, `BRIEF.md`, `PLAN.md` (head and tail), `judge.py`, `request.py`, `optimize.py`
(module docs), `agents/`, `skills/morphogen/SKILL.md`, `demos/entity-resolution/README.md`. Not read: the code bodies, the
rest of the standard (sections 6-8, 10), `contracts.md` section 5 in full.

**Calibration (decision 2).** The harness's is the fuller one, with the same core (isotonic, Wilson): a record per risk
level, `bound_to` the model, config, observer and SKILL.md hashes, k-fold ECE, a choice between two raw scores by
held-out ECE, no threshold below a minimum of labels, and a `CalibratedGate` that applies it. It reads labelled runs
(traces plus `evaluator/labels.jsonl`). `calibrate.py` should become an adapter that writes those, not a second fit.
Still to do: map one `.graphboard/extract.jsonl` decision to a one-step trace and a label.

**A correction to our own numbers.** The standard's section 9 says: fix the plan before the evidence comes in, judge
once, and never check until a bound happens to pass. `calibrate.widest` scans cut-offs and reports the first that passes,
so its bound is in-sample and optimistic. The cross-fitted two-tier test (lines tuned on one half, scored on the other)
is the valid evidence; the `0.957 / 2.7%` figure is not. `principles.md` now says so.

**What risk bars imply.** The standard's proposal puts `write` at no more than 0.5% wrong takes. Our best type accuracy
is about 96% (about 4% wrong), so nothing extracted can write to the board unreviewed, which is what the approval queue
already does for `inferred` evidence. The bar is for a person to set per skill; it is not ours to loosen.

**Cases.** The standard records each decision with no outcome ("whoever knows them must add them"). `.graphboard/*.jsonl` plus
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

### Morphogen's answers (its own agent, 2026-12-06; citations are its, not checked here)

**Revised.** A second run with a different model in charge on the Morphogen side (same day) kept most of this and revised
three answers and added two points; see "Revisions" below. Where they differ, the revisions hold.

1. **The A/B/C test has not been run.** No result, script or evidence record; `PLAN.md` 7e is a plan and `CLAUDE.md` says
   the value claims "have not been tested". Arm C cannot be tested today: the selector chooses among optimizers
   (`optimize.py`, Bandit) and **does not choose scope**, which `BRIEF.md` lists as an open question. The most that can
   run is a bandit over optimizers against a fixed optimizer. So "Morphogen as the whole role" overstates what is built:
   today it is a gate plus an optimizer picker.
2. **Choosing its own measure.** Held in code for a candidate: `better`, the scorer, the tests and the change list come
   from the base commit (`judge.py`), default deny refuses edits to `morphogen.yaml` and rule files, and `tune` writes only
   names inside a cell's declared space. Not held: (a) with `autonomy: merge` an agent merge advances the base, so "a rule
   change needs a reviewed change" is a process rule, not a code guarantee; (b) if a scorer, test or data file falls inside
   a cell's `change`, it is changeable, and nothing warns of the overlap; (c) `prior_from_evidence` feeds earlier pass
   rates into the selector, a small uncounted leak from held-out outcomes; (d) a poor proxy is untouched.
3. **Verdict budget: almost nothing.** Every verdict uses alpha 0.01 with no correction for how many candidates were
   judged; only flat daily caps (`trials_per_day`, `probes_per_day`). The sign test controls luck inside one verdict, not
   across a campaign, so a loop judging hundreds of equal candidates ships false passes. Fixed held-out sets (Re-DocRED
   dev, PET) wear out. It agrees with "fix the plan first, judge once" and would build a per-target verdict budget with
   alpha split across it, or a fresh held-out slice per release. Not built. Its view: this matters more than the selector.
4. **A host model server or a GPU is not reachable from a judged run.** Runs get no network or a private one, 1 GB and
   1 CPU, no GPU flag. Only a gateway container is reachable. Options, its order: GLiNER inside the gateway container with
   GPU passthrough on that container; GPU passthrough in the runner (a core change needing red-team tests); or score on
   cached outputs so the cell calls no model.
5. **No remote:** fine; the judge uses local git worktrees.
6. **An LLM selector policy:** small (one class, a guard that refuses a name outside the approved list). The half that adds
   catalog entries should stay unbuilt. Build it only after Q1 shows the bandit selector earns its place.
7. **The entity-resolution demo** is only a demo cell, nothing meant to be shared. It could serve as a benchmark if the
   data and scorer were split out of `er/`.

Its three disagreements, which I accept: "whole role" overstates what exists; selector approval power is safe only if rule
changes stay human-reviewed (code enforces it for candidates, not for merges); and the missing verdict budget matters more
than the selector.

**What follows for graphboard**
- Keep `autonomy: review` for any cell whose `change` could reach rules, lines or the pack.
- Judge **policies over recorded answers**, not live models. The harness has a `RecordedDecider`; `extract.py` can replay
  `.graphboard/extract.jsonl`. A cell then needs no GPU and no network: it asks "do these lines, this margin rule, this
  routing do better on held-out recorded cases", which is the promotion decision that matters. Changing the model or the
  wording needs fresh model calls and stays a practice probe outside the judge until a GPU path exists.
- A verdict budget is the first piece to build, in Morphogen, before any whole-role work.
- Staging, in order: (1) verdict budget and a warning for scorer/test files inside a `change`; (2) the A/B comparison
  that can run today (bandit against a fixed optimizer, with repeats and an A/A estimate); (3) scope choice; (4) an LLM
  policy. Each earns the next.

### Revisions (second run on the Morphogen side, 2026-12-06; its citations, not checked here)

- **Q2, the base.** Overstated before. Morphogen makes a verdict honest for whatever base it is given; it does not protect
  the trunk. An agent with shell and write access can commit straight to main without asking the judge, so who can write
  to the trunk is the real boundary, and it sits outside Morphogen. Pinning the base closes one path only (an agent naming
  its own rules commit as the base), which matters for CI, intake and a Morphogen that merges on a pass.
- **Q5, no remote.** Works mechanically but nothing in code protects the trunk. For graphboard: run the judge under a separate
  user account, send candidates in as git bundles (intake), only the owner moves the base, fast-forward only; or a
  `pre-receive` hook on a local trunk repository that runs the judge. Standard git, not provided by Morphogen.
- **Q3, the verdict budget is not a small fix.** The scorer contract returns totals only (one JSON object of numbers and a
  count), with no result per case, so the judge has nothing to pair across cases. Comparing over cases needs a contract
  change: the scorer prints a result per case or document and the judge tests across them. A scorer that redraws random
  samples each round does not work: the samples overlap and a sign test across rounds overstates certainty. Until then the
  only protection on a fixed set is each cell's minimum gain, which is not a statistical guarantee.
- **New: Goodhart does not decide the role question.** Only the party holding the held-out set can count the verdicts it has
  given out, and that is the judge, so the verdict budget belongs in the judge whoever dispatches (the harness, Morphogen
  or a person). For merging the roles: the selector sits beside the verdict history. Against: a second party that could
  refuse is lost. Either way `prior_from_evidence` is the one place verdict outcomes feed back into what to try next.
  Its advice: merge or do not for convenience, not as a defence against Goodhart. **This corrects the framing in my
  "Morphogen as the whole external role" section above, which treated the whole role as the fix.**
- **New: the planned test cannot measure the first claim.** The entity-resolution cells in its plan change only bounded
  numbers, so a parameter search has nothing to cheat with; arm A against arm B there shows only overfitting to the
  optimizer's own evaluator. Measuring the cheat rate needs a cell where the improver edits code or text, with a coding
  agent as arm A. **A graphboard extraction skill scored on recorded decisions would be such a cell**, and may serve better than
  Abt-Buy.
- Not verified: whether the gateway container can reach a model server on the host under rootless Podman
  (`host.containers.internal`). Test before relying on the gateway route.

**What this asks of graphboard**
1. Scorers print a result **per case** (per entity or document, with its gold label withheld from the judged code), not
   only totals. The Re-DocRED scripts already keep per-entity rows; make that the contract.
2. A replay mode in `extract.py`: run the lines, margin rule and routing over recorded decisions (`.graphboard/extract.jsonl`)
   with no model, so a cell needs no GPU or network. Changing the model or wording stays a practice probe.
3. Keep the trunk as the only place a change lands, and keep committing only when asked. Anything that lets an agent land a
   change without the owner is the real exposure, whichever judge is used.
4. Offer the extraction skill as the first code-and-text cell for Morphogen's comparison.

### Answers to the four design questions (Morphogen on main 9769a0b, the Opus-led session `morphogen-4b`; designs are sketches, code facts checked by it)

1. **Per-case scorer.** The scorer keeps its last-line totals and adds one key, `per_case`: `{case_id: {group, metric...}}`
   (plus `cases_seen` / `cases_expected`). The judge refuses unless base and candidate report the same case ids, takes
   the per-case difference, **sums within a group** (a document; cases in one document are correlated, so PET is 45
   independent units, not hundreds of spans), then runs the exact sign test it already has across groups (for 0/1
   accuracy with one case per group this is McNemar). Minimum-gain bar stays, on the mean of group differences.
   Roughly 100 to 150 lines in `judge.py`, after red-team tests for dropped, added or mismatched case ids. In replay with a
   deterministic scorer one round is enough. **Leak rule:** never write per-case values from the private set into the
   evidence log or the verdict the author sees; record groups, wins, losses, ties, p and the gain only.
2. **Verdict budget.** Kept in the evidence log, keyed by the digest of the sorted (case id, label) pairs, so reordering
   the file does not reset it: `heldout: {digest, budget, alpha_total, alpha_used, n}`. The operator sets it in
   `morphogen.local.yaml` beside `private` (not the base). Bonferroni to start (0.05 / 20 = 0.0025 a verdict); when spent,
   the judge refuses. Returning pass/fail and a rounded gain reduces wear-out. Two methods to read, cited from memory and
   unchecked: Thresholdout (Dwork et al.) and the Ladder (Blum and Hardt). The count holds only under intake (4).
3. **A cell for the extraction skill** (draft in the reply; metric syntax to check against its README). Fixes:
   - **Wrong-headed: wording.** In replay no model is called, so a wording change moves no number. Keep it out; it needs a
     live cell behind the gateway with its own budget.
   - **Wrong-headed: more routing to the model.** Replay can judge a policy that sends *more* cases to the model only if
     every record holds the model's answer, including cases the current lines settled without it. Otherwise limit
     candidates to sending fewer, or record the model's answer for every case.
   - The model's answer for a routed case must come from the recorded file, not from what the candidate prints.
   - Records must carry no gold label and no approval outcome (the judge checks only that `inputs` is outside the repo and
     does not overlap `private`). The `verdict` field is the system's own decision, never a person's.
   - Keep `tests/`, the replay entry point and the scorer out of `change`; `adapters/*.py` only if no test or replay code sits
     in that folder. Nothing warns of an overlap yet.
   - Until 1 and 2 exist a verdict means only "beat the base by the bar on this fixed set".
4. **Trunk.** Use **intake under a separate user account**, not a `pre-receive` hook (a hook owned by the same user protects
   nothing against an agent running as that user). Author side may run only a sudoers-named
   `git bundle create - CANDIDATE ^main | sudo -u JUDGE morphogen intake judge NAME`; `intake advance` moves the base
   fast-forward only, with the owner's password; the judge's clone must be clean, bundles are capped at 512 MB; answers, the
   evidence log and `morphogen.local.yaml` live in the judge user's home. Rootless Podman is per user, so the sandbox image and
   any gateway must exist under the judge user. Not run end to end. `prior_from_evidence` applies only with the `selector`
   optimizer (name a fixed one to switch it off), reads only pass/fail already released (so the budget already counts it),
   and is not recorded; recording it in the tune record is a few lines.

Its order for Morphogen: per-case test, then budget, then the overlap warning.

**What this means for graphboard's data.**
- `redocred-40.json` already holds, for every gold entity, GLiNER's span, label and score *and* the decision model's answers
  for all three types. That is the "model answer for every case" replay needs, so routing and lines can be judged in both
  directions on it. It also carries `gold`, which must move to a private file; case ids and groups (document) are there.
- Ordinary `extract.jsonl` logs only hold answers where the model was asked. A recording run that asks the decider for every
  candidate (one `choice` question makes it cheap) is what a replayable corpus needs.
- **Owner's decisions:** setting up the separate judge user and the sudoers rule is OS-level and yours; so is who holds the
  `intake advance` password. I will not do either.

### Answers from the Dual-Process Harness session (2026-12-06; full text in `../Dual-Process Harness/s1-specs/graphboard-answers.md`, its file references, not checked here)

1. **Calibration input.** `cascode calibrate` needs run directories today. `record.build(rows, bound_to)` reads only `risk`,
   `wrong` and `scores{confidence, p_choice}` per row; below 200 labels per risk level it gives the identity curve and no
   threshold. Proposed, awaiting its owner's go-ahead: `cascode calibrate --decisions FILE.jsonl --bound-to BOUND.json`,
   lines `{risk, label, label_source, scores, split?, situation?}`. Then graphboard's adapter writes that file and
   `calibrate.py`'s fit can go. **Its own `choose_threshold` has the same in-sample flaw** (scans cut-offs on the rows the
   curve was fitted on, so `error_upper95` is optimistic); fix planned. Its arm results use separate test seeds, so they
   are unaffected. Our finding that escalated cases are harder is its plan 2a (per-situation fit), hence `situation`.
2. **15-option `choice`.** Never measured before (its largest was 8). Smoke probe against the local Flash v1.3 Q8_0 on GPU:
   15 invented business types, 16 sentences it wrote: 14/16 top-1, about 320 ms each, probabilities sum to 1; both misses
   near-ties. The wire works. Calibration unmeasured; needs a few hundred labels from text neither side wrote (PET).
3. **Reasons.** Verdicts run / refused / finish / escalate. Handoff reasons emitted: `no_confident_action`, `refused_once`,
   `escalation_requested`, `novelty`, `audit`, `observer_error`, `s2_only`. `trigger_conflict` and `risk_floor` are declared
   but never emitted. `tie` and `disagree` do not exist (the gate keeps only the weakest probability, not the top-two
   margin; no cascade yet); both can be added as a c0 change when the cascade lands.
4. **Document labelling fits its Environment contract** as a generic `doclabel` environment reading a neutral file (lines and
   candidates, ontology `{type: description}`, gold in a separate evaluator-only file) written by a bench script on our
   side. Actions `label(span,type)` (write), `hold(span)` (read), `skip(span)`; merge and drop are destructive and belong to
   a later resolution environment. Profile: workflow, no refusal, no stopping early, steps = number of candidates.
   Proposer recall caps the score, so report it separately. Caveat: PET's 45 documents split into dev and test sit near the
   200-label floor. Owner's call; BabyAI comes first for them.
5. **Formats.** Recommends `../system1-skills/schemas/`: extend `case.schema.json` with label, source, risk and raw scores (or
   add `labelled-decision.schema.json`) and add `calibration.schema.json`. How proposals reach the standard is the owner's
   open decision.

Decisions this settles in practice: the calibration owner is the harness (decision 2) once `--decisions` exists; the shared
format home is the standard's `schemas/` (decision 3), pending its owner. Not ours to decide: whether the harness adds
`--decisions`, the `doclabel` environment, or the schema proposal.

### Correction from Morphogen (2026-12-06; its own word, not checked here)

Its earlier answers were read from a checkout 39 commits behind main. The substance holds; changed since:
- **No `morphogen.yaml`.** Cells are now `spec.morphogen` on Backstage entities in `catalog-info.yaml`; project settings
  (sandbox, budget, autonomy) sit on one System; `morphogen.local.yaml` is unchanged. Cell fields as drafted: `change`,
  `run`, `score`, `tests`, `better`, `rounds`, `timeout`. Check against its README and `schemas/morphogen-spec.v1.json`.
- **The base gap is closed** (its #117, #119): a verdict is taken only against the trunk or a commit on it; the trunk's
  name comes only from the operator's `morphogen.local.yaml`. Intake is still the boundary against an agent running as the
  same user.
- **Per-case scoring is being built** (its plan 8b): the scorer's last JSON line adds
  `"per_case": {id: {"group": doc, metric: value}}`; the judge averages over rounds, sums within groups, sign test across
  groups for the primary metric; same case ids required on both sides; only counts reach the verdict. Constraint metrics
  (such as `max_regression`) still use the test across rounds until its 8d. The verdict budget (8c) follows.
- Its plan now has three roles under separate Unix users: an improver, an adversary (proposes cheats, intent tests and fresh
  held-out cases) and a deterministic judge.
Points (a) to (g) in the design answers above still stand.

### Morphogen on the PET cell, the host minimum and Substrate (2026-12-06; its text, checked by it only in part: it read `pet_replay.py` and the heads of the records, ran nothing)

0. **A call count printed by candidate code is the candidate's claim.** With the decision model's answers in the run's inputs,
   changeable code can read them and print "no call". So: **(A) first verdict:** a cell that may change *settings only*
   (`bench/pet_policy.py#GLINER_MIN`, `#DECIDER_MIN`, in ranges); the routing function and the run script stay frozen at the
   base, so the count comes from base code. **(B) later:** a code-and-text cell needs the answers served from an operator
   container behind the gateway, which logs each call with the run id; the scorer then counts from the log. Until then a cell
   with changeable adapters can use accuracy only as its deciding metric.
1. **The cell** (current schema): `change` the two settings; `run: python bench/pet_run.py` (prints `id<TAB>label<TAB>call`);
   `score: python bench/score_pet.py` (runs from the base, reads `$MORPHOGEN_PRIVATE/gold.jsonl`); `better`: `model_calls`
   lower (min 0.02, absolute, mean) primary, `accuracy` higher with `max_regression 0.005`; `rounds` repeats 4, max 8
   (constraints are still tested across rounds until its 8d, and a deterministic replay needs about 7 rounds to fail a real
   regression at p <= 0.01). The gold the scorer reads is the **resolved** gold per candidate id (overlap rule applied in
   advance), limited to the headline set so the policy cannot change which cases count. Local settings: `inputs`
   (`records.jsonl` only), `search` (dev answers), `private` (test answers), all **outside the graphboard tree** (the judge refuses
   `inputs` inside the repository even when ignored; `bench/data/pet` does not qualify, and also holds the dataset with labels).
2. **Host minimum with no GPU or network:** git, Python 3.12, uv, Morphogen from GitHub, rootless Podman with the sandbox
   image pulled first, disk for two worktrees per verdict; runs get no network, 1 GB, 1 CPU. Against an agent running as the
   same user this is not enough: for verdicts that count use intake (a second Unix user owning answers, clone and log, plus one
   sudoers rule); a repository with no remote is fine. Per-case scoring (8b) is its PR #120, complete and tested, waiting for
   the owner's merge. The first verdict need not wait for the budget (8c): plan first, tune on `search` only, judge once,
   count each test verdict by hand (17 test documents will not stand many).
3. **For Substrate, missing for a stable wire:** request/v1 as a published JSON schema; a verdict/v1 output schema; documented
   exit codes and a "stop" outcome; intake as the default path; the board contract both ways (Backstage entity files in,
   evidence records out; its proposal `docs/contract.md`); later a queue for the adversary's proposals; versioned releases
   (0.10.0 not tagged yet). Entry points that exist: `morphogen request FILE`, `morphogen intake judge NAME`, `morphogen pr`,
   the MCP server and the CLI.

### The mapping contract (Morphogen PR #122, `docs/contract.md`, owner's split decided 2026-12-06)

Mapping lives with the mapper; Morphogen works on cells, the judge, the improver and the adversary; **files only**. Map to
Morphogen: Backstage entity files (`catalog-info.yaml` plus Location targets; `spec.morphogen` on cell entities; component,
system, domain, AiResource = cell; API = interface; `lifecycle: candidate` = option, `type: role` = role). Morphogen to map:
evidence records (hash-chained, counts only, JSON Lines export planned, plan 8o). Rules for the mapper: the catalog is the
judge's rules and reaches the trunk only through review; never write `morphogen.local.yaml`; no held-out data in the
catalog; a cell's `change` never covers its tests, workload or scorer.

graphboard's answers (sent to Morphogen): the Backstage files are an **export** from graphboard's own store, a small function that
does not exist yet; people mark which items are cells and own their rules; evidence is read from a JSON Lines file after
verifying its chain, and recorded on the cell's item with a new proof kind for judge records (not graphboard's weaker
`inferred`); option shape (`fills`, `parameters`, `licence`) is plausible but untested until the judge reads it. Nothing
moves between projects before graphboard writes the same entity files. Verdict budget defaults: 5 per held-out set, alpha 0.05.

### Morphogen changes that touch graphboard (2026-12-06; PR #125 merged, #126 awaiting the owner's merge)

- A deterministic scorer on a fixed held-out set must print `per_case` (`{id: {"group": document, metric: value}}`) beside its
  totals; the judge now refuses to pass a totals-only one, since its rounds are only reruns. `bench/score_pet.py` already does
  this (group = document). At alpha 0.01 per verdict a set needs at least 7 groups that all improve before a pass is possible;
  PET's test directory has 14 documents with proposed spans (17 documents in all), so there is little room, and the 8r status
  warning will say so.
- The evidence file (#126): one line of canonical JSON per record in `seq` order at `<git common dir>/morphogen/evidence.jsonl`
  or the operator's `evidence_file`; `morphogen evidence --export FILE` writes the same lines. **When graphboard reads it, keep
  the raw lines, not only what is derived**: that copy is an anchor, and `morphogen evidence --verify --against COPY.jsonl`
  names the first record a rewritten log no longer holds as we saw it, which the chain alone cannot detect.

# The librarian: graphboard's learning as its own cascade (proposal, 2026-12-10)

Status: a proposal from a conversation with the user. Nothing here is built. Sections 3 to 5 carry forward the ideas
worth keeping from Morphogen's old `stack/` design notes (2026-10-28, never committed, removed 2026-12-10). The rest of
those notes (a Go actor kernel on NATS, an in-memory mutable store, an optional judge) was superseded by the 2026-12
decisions: Postgres is the store, the outer loop is stages run by any engine, and the judge is segregated and
deterministic.

## 1. The split: a small action space for the agent, a librarian for the graph

The user's framing: graphboard's auto-learning and recall is its own Cascode agent, and that keeps the main agent's
action space small.

- **The main agent** gets relevant beliefs injected by the prompt hook (recall). It has at most two memory tools: `note`
  ("this surprised me") and `ask` ("what do I believe about X?"). It never types, links or revises concepts itself.
- **The librarian** is a cascade that runs on hook events: prompts, tool results, and source changes from `watch`. In
  Cascode's environment terms:
  - observation: new text and changed sources (`sources.py` and `watch` become its input stream, built on Cascode's
    stream, observer and encoder parts instead of graphboard's own, as `calibrate.py` already uses Cascode's fit);
  - actions: graph edits (new concept, same-as, link, propose a hypothesis, supersede, recall this here or not);
  - feedback: later evidence on whether a recalled or supported belief held. It goes to calibration only, never to the
    decision itself.

## 2. What compiles to System 1, and what never does

- **Routine decisions compile:** same-or-new (`same.py` already decides it, with calibration), which type, which relation,
  and recall or not. Each starts as System 2 following `skills/concepts/SKILL.md`, is logged to Cascode's ledger, and
  moves to System 1 as cases accumulate. The measure is the librarian's call rate falling, the paper's claim on a second
  workload.
- **Abduction stays System 2:** "___ would explain why O". It is rare and creative.
- **Testing never compiles into the librarian.** A hypothesis becomes `supported` only on evidence from outside the
  agent: a source, an observation, or the judge. The memory pack's gap rule already flags a `supported` with no test.
- **The SKILL.md stays.** It becomes System 2's procedure for the librarian, in the system1-skills format, which is what
  lets it compile. The same document serves an agent reading it now and the cascade that learns from it later.

## 3. Trust across sources (from the old notes)

When two sources disagree about the same subject and predicate, a trust function chooses which to believe and computes
the belief. It weighs the source's reliability (calibrated from its past record, which `calibrate.py` can fit), recency,
and corroboration. Unlike the old notes, the loser is superseded with history kept, not overwritten.

## 4. Truth maintenance (from the old notes)

A derived belief records its premises (a `derivedFrom` relation, or `tests`/`evidence`). When a premise is refuted,
superseded, or goes stale (`sources.py` marks claims stale), the dependants are flagged and their confidence is capped
at the premise's. When the premise is restored, they are re-supported. The principle: a conclusion is never more
believed than its weakest premise (no amplification).

## 5. Predictions, verdicts, and intended against observed (from the old notes)

- **A plan carries a prediction:** a target, an expected value or band, and a risk class. A verifier separate from the
  planner later returns `holds`, `fails` or `untested`. This is the same shape as a hypothesis's `tests` relation, and
  can be stored that way.
- **Two views of a system:** *intended* (from compose files, descriptions, approved plans) and *observed* (from
  telemetry and sources). Drift is the difference, in three kinds:
  - `modified`: a running setting differs from what is intended;
  - `obsolete`: something intended has nothing running for it;
  - `novel`: something running that nothing intends.
  A plan closes drift by changing what runs or by changing the intent. This fits the software pack and the `self`
  board, where the agent is the system.

## 6. Order, if built

1. Dogfood first: see which memory friction is real.
2. A ledger of the librarian's decisions with System 2 only (the skill as its procedure); no System 1 yet.
3. Truth maintenance (small; it reuses `stale`, `supersedes` and `tests`).
4. System 1 for same-or-new, the decision that already has calibration.
5. Trust across sources; intended against observed for the software pack.

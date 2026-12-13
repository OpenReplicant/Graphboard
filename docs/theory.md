# The theory of everything, with business as one domain

Written 2026-12-04 from a working conversation between the owner and Claude. It records the ideas, what has been built
to test them, and what has not been shown. Everything here is open to change.

## The claim

Things (worlds, objects, systems, organisations, knowledge) can be understood as **parts with slots, catalogs of the
options that could fill each slot, and connections that describe how parts relate**: a data channel, a function call,
a fastener, gear teeth. Nodes and edges give the shape. **Ontologies give the types and meaning that let the shape be
computed with.**

The same structure applies to itself: ontologies are options for a slot, so there are catalogs of ontologies, and
catalogs of places to search for them.

An agent builds and grows these models from three kinds of input:

- **conversation**;
- **sources**: documents, code, data, web pages;
- **embodied experience**: what it observes, does and sees happen, in a game or a robot.

Business mapping, where this started, is one domain: a pack.

## The four pieces

| Piece | Question | In graphboard |
|---|---|---|
| Part | what is it, and what is it made of? | items; `partOf` |
| Port | what can it connect through, and what does it require? | `port` items with `requires` |
| Connection | what joins two ports? | `connection` items, judged port against port; plain links stay bare |
| Ontology | what types exist, and which fit together? | packs and each board's own types; compatibility through `requires`, not yet from types |

A **slot** is something needed. An **option** could fill it. A **catalog** knows what options exist, or where to
look. "How would I find this out?" is a catalog of sources.

## The graph as a representation

The graph plays the role of a model's internal representation:

| Role | Does | Examples now |
|---|---|---|
| **Encoders** | input to graph, knowing an ontology | the model with a mapping skill; the Python extractor; `fetch` |
| **Representation** | typed items, links, sources | the board's Cognee dataset, exported as YAML, JSON lines and Turtle |
| **Processors** | graph to graph, or to an answer, depending on ontologies | checks; `impact`; SPARQL; `candidates`; a what-if |
| **Decoders** | results into a modality | graph views, tables, context slices, replies |

Each role is itself a slot with options: a rule, a script, a fast decision model or an LLM. A **pack** then becomes an
ontology plus the encoders, processors and decoders that understand it, described by a simple configuration card.

This is representation learning approached from the other end. The usual form learns vectors from data. Here the
representation starts as chosen types, and learning is acquiring types, parts and connections, then, later, vectors
and predictions. The two meet where embeddings suggest types, matches and likely fits, and the ontology and checks
decide what counts.

## Managing the option space

Ontologies make the data meaningful and also multiply the options. In order:

1. **Types prune.** A gear cannot fill a data channel.
2. **Constraints filter.** Licence, module, voltage, teeth.
3. **Hierarchy limits scope.** Solve a branch; expose only its outer ports.
4. **Catalogs fill on demand.** Search when a slot is open.
5. **Ranking comes last,** and is where learning helps first.

## Hierarchy, and where the lines go

Subjects are branches of a `partOf` hierarchy, to zoom into, not separate boards. The one reason for a hard line is
**who may see something** (and being able to hand over or delete it whole). The proposal, not yet built:

- spaces by confidentiality: `public`, `mine`, and one per client;
- links point only toward less private;
- long-term memory is how `mine` grows; the agent's self-model is the branch describing it;
- moving a lesson from client work into `mine` is a reviewed step.

Today the boards are still separate folders.

## Toward a graph world model

The owner's research brief of 2026-11-29 (MetaSoar, "KG-Grounded Hierarchical JEPA") defines a hierarchy of
latent world models whose levels and entity slots come from a knowledge graph. An earlier decision there (M-18) keeps
H-JEPA as one part of a larger model, with knowledge remaining claims with provenance.

| Needed for that | graphboard today |
|---|---|
| Entities and hierarchy | entities; hierarchy only as ordinary links |
| State that changes over time | episodes as files; no persistent world state |
| Actions and their observed outcomes | `experience` pack |
| Embeddings | no |
| Learned prediction | counted one-step rules; `impact` follows declared links |

**Embodied experience** is the missing input, and the route there. It needs an encoder from episodes (what was seen,
what was done, what followed) into the graph and into a time-ordered record. The dual-process harness already runs
worlds (an order desk, BabyAI) with an observe-and-act contract and traces, so it is the natural first source. The
graph would hold what persists (objects, relations, rules learned, with the episodes as sources); trajectories would
train prediction; and predictions scored against the next observation would keep the model honest. Whatever grades the
agent stays outside its reach.

## Fast and slow

Where a choice is among known options, a fast decision model can take it over from the LLM once it has shown it can.
First candidate: **entity disambiguation** (which known thing is this mention, or is it new, or can't tell?), gated
by how bad a wrong merge is. Then type assignment, duplicates, and whether a quote supports a claim. Every approval
or rejection the user makes is a labelled example.

## The agent

It should understand and modify itself, and grow a long-term memory from whatever it learns. Built: a memory board, a
board of its own code refreshed at each start, a separate workspace for changes that a person merges, and an approval
setting (review all, auto-add, auto) enforced on its board edits. It has not yet been run with a model. The safeguards
are not a sandbox.

## Discussed and set aside for now

- A **context graph** as the agent's environment (world graph, context graph, log), served over MCP so any harness can
  use it. It could stand in for much of the chat log. Prompt-cache cost is a measure to balance.
- A shared long-running service holding several environments.

## First test of the central claim (2026-12-04)

A slot states what it requires of properties; `candidates` judges each option **fits**, **fails** (why) or
**unknown** (what to find out), and says which fits rest on unsourced properties. The same code ran on:

| Case | Result |
|---|---|
| Made-up gear pair (`examples/gears`): module and pressure angle taken from the pinion, a range of teeth, a bore | one fits; two fail (wrong module; too many teeth); one unknown (pressure angle) |
| graphboard's graph visualizer slot (requirements chosen by Claude as an example) | AntV G6 fits, on properties without a stated source; five fail |

**What this shows:** one small mechanism handles a software slot and a mechanical one, and three-valued answers turn
gaps into questions.

**What it does not show:** both cases are tiny, and the gear data is made up. Most visualizer properties are model
recall. Requirements compare one property at a time: nothing yet expresses a relation between properties, such as a
gear pair's centre distance from module and tooth counts. There are no ports or typed connections. Parts that each fit
need not make a whole that works.

## What would count against the theory

- Domains needing a different mechanism for each kind of slot, with little shared.
- Models that take more effort to build than the questions they answer are worth.
- A graph slice that answers no better, or costs no less, than giving a model the raw material.
- Hierarchy summaries that lose what the question needed.
- Continuous, fuzzy or emergent behaviour that clean parts and ports cannot carry.

Prior work to check before inventing: SysML v2 and Modelica (ports and connectors), product configuration (slot
filling under constraints), category-theoretic accounts of composing wiring diagrams, object-centric world models.
These are named from general knowledge and have not been reviewed here.

## Core work after the first test (2026-12-04)

- **Relations between properties:** derived values (`derive`) and rules (`requires: {that: [...]}`). The gear
  example now derives pitch diameters and centre distance, and rejects a gear that breaks the space available.
- **Ports and connections** are items, so they carry sources and properties; connections are judged port against port,
  and `impact` crosses them.
- **Roll-up** sums a `partOf` branch: what it holds, what crosses its edge, what is open. Not yet in the dashboard,
  and not yet tested for whether it answers questions as well with less text.
- **Module contract:** a pack card lists encoders, processors and decoders; only the software pack's encoder uses it.

Still missing then: embodied experience, state over time, units on numbers, tolerances, and solving (the board judges given
values; it does not search for values that would satisfy the rules).

## Embodied experience, first version (2026-12-04)

The `experience` pack keeps episodes as files and puts into the board what persists: the world, its actions, and rules
for what each action changes. Rules are counted, with up to two conditions, with no model involved. An effect can add
a number, copy a neighbouring value (possibly negated), use the action's parameter, or set a value. Every fifth
episode is held back for scoring. Two harness worlds, same code:

| Held-back episodes | Changes foreseen | False alarms | "Nothing changes" foresees |
|---|---|---|---|
| Order desk | 342 of 342 | 0 of 1926 | 0 |
| BabyAI (50 recorded episodes) | 412 of 695 (59%) | 49 of 444 (11%) | 0 |
| BabyAI, 40 fresh random-action episodes on dev seeds | 1215 of 2695 (45%) | 697 of 2855 (24%) | 0 |

It recovered that going forward brings things one step nearer, and that turning exchanges "ahead" and "to the side"
with a change of sign. The effect types were widened after seeing the first scores (50% and 55%), so held-back figures
are somewhat optimistic; the fresh set was not used to choose them. The order desk is small and deterministic, so a
full score there says little. In BabyAI most misses come from things leaving and entering view: a rule over one
observation cannot know what it cannot see. That needs a persistent world state, which is the next piece. On the
random episodes the rules predict fewer whole steps than "nothing changes" does (293 against 384 of 1160).

## Features, slots and parameters

A **feature** is the general term: any named property something carries, and so any dimension of a representation.
The ontology says what it means (its type, unit and range). What differs is **who sets it**:

| Role | Set by | In graphboard |
|---|---|---|
| Fact | the world; we record it | a property with a source |
| Parameter | us, tuned within a range or choices | a `parameter` item |
| Slot choice | us, picked among alternatives that have properties of their own | `fills` a `slot` |
| State | the world, changing; we observe it | features in episode files |
| Derived | computed from others | `derive` |

So "feature" does not need its own type: parameters, facts, state and derived values are all features. Standard
vocabularies use the word differently, to be careful of: in SOSA/SSN a *feature of interest* is the thing observed, not
its property; KerML and SysML v2 use *feature* broadly for the members of a type. Both are from general knowledge and
not checked against the specifications here.

## Options noted, not started

- **SCAD module:** a design graph and diagram before and beside OpenSCAD scripts, checked against a spec, with measured
  geometry fed back. Candidates to reuse: existing OpenSCAD MCP servers; BOSL2 (BSD-2) for gears. OpenSCAD is not
  installed here (the system repositories offer 2021.01).

## Next

1. Persistent world state: keep what has gone out of view, and predict from that.
2. Roll-up tested on whether high-level answers stay correct with much less text; zoom in the dashboard.
3. Entity disambiguation, test set first.

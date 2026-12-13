# Boards: one kind, used as a knowledge graph or as an agent's context (design proposal, 2026-12-11)

Status: a proposal, written from a conversation with the owner on 2026-12-11. Nothing here is built unless the build plan's
"What exists" table says so. Revised on 2026-12-12 after the owner agreed there is one kind of board, and again with his answers to the
open questions (section 11 records them, as settings with defaults), and a third time with fixes from two reviews he asked
to have applied (several claims on one field, anchors, one upper mapping, window safety, a thin first slice; then actor
identity, several writers, actors read from settings, preconditions as SPARQL ASK, ledger rotation, and the build plan
moved to its own file with acceptance criteria). It extends `architecture.md` (the blackboard)
and `theory.md` (parts, slots, options), and picks up the
"context graph" that `theory.md` set aside on 2026-12-04.

What the owner settled in that conversation, in his words:

- "any board could be a knowledge graph, any board could be an (multi)agent context. each board only defines a few
  parameters/sets"
- "its probably fine having the main store be state-based, and its simple enough to save logs as a ledger, hash chain
  them if necessary"
- "forgetting and archiving are just as important as other operations"
- "a board could serve as a live context window, and just like any other board there are observers encoding claims,
  processors looping/reacting, and can host an action space"
- Graphboard ties sources together through "interchange operations": it "plugs into any DB, data source, or file type"
  and graphs them into shared boards, "maybe this is where we limit ontology sets".
- Backstage's Component, API, Resource and System are "a gross oversimplification" as the schema of everything.
- On 2026-12-12: "there's not much of a difference here or just looking at different ways to interface with it and
  maybe a pre-selected ontology set for agents". Asked whether to frame it as one kind of board, with agent context a
  pack plus an interface, he said "Yes".
- On 2026-12-12, answering the open questions: "make anything that can be an option. Adapters kind of works for both
  encoding and decoding or formatting etc. I don't know about an upper ontology maybe we should pick one that's generic
  and keep a catalog of everything that is available within licensing I guess. Adapters, processors, etc might be best
  as an actor network framing". He also put ontology management, discovery and mapping at graphboard's top level,
  "along with the actors that interface".

The owner asked for the agent-context part to be designed ("i'm not sure what exactly it would look like for an agent
context... design."). Section 5 is that design: an `agent` pack that any board can take, not a separate kind of board.
Everything else is a proposal too, to accept, change or drop.

## 1. The idea in six lines

1. A **board** holds **claims**: "this source says this about that". Items are bundles of claims.
2. The board's **state** (`board.yaml`) is the current set of claims; the graph files are a projection of it.
3. A **ledger** beside the state records every change: who observed or decided what, caused by what. It can be
   hash-chained.
4. Each board declares **a few parameters**: what it speaks, what feeds it, which actors work on it, what it can do, what it
   keeps, and who decides.
5. There is **one kind of board**. What a board is used for comes from two choices: its **packs** (pre-selected
   ontology sets, as `software`, `business`, `memory` and `experience` are today) and its **interfaces** (how something
   reaches it). Add the `agent` pack to any board and it can be an agent's context, with no copied data.
6. Every board speaks a small **shared core**, so boards with different vocabularies still link up.

### Every board has the same parts

| Part | Does | Today |
|---|---|---|
| Channels | where inputs come from: files, repos, databases, APIs, messages, other boards | `sources.py`, notes, fetch |
| Encoders | turn an input into claims in the board's vocabulary | pack encoders, the Cognee extractor (`graphboard_cognee`) |
| Processors | read claims, write claims or answers, on a trigger | pack processors, `same.py`, `compat.py` |
| Actions | change something outside the board | nothing yet (section 5.4) |
| Decoders | turn claims into an output for a reader | `export`, `render`, `context` |

Whatever does any of these, a person, a script or a model, is an actor (section 7). What differs from board to
board is not these parts but which packs it speaks and which interfaces it is used
through:

| A board used as | Packs | Interfaces |
|---|---|---|
| a knowledge graph (a systems map, concepts) | `core` plus domain packs (`design`, `software`, `backstage`) | content screen, CLI, MCP `search`/`query`, SPARQL |
| long-term memory | `core`, `memory` | the Claude Code plugin's hooks, MCP `recall` |
| an agent's context | any of the above plus `agent` | MCP (window and actions), Cascode's environment adapter, the chat beside the content screen |
| a world an agent learns | `core`, `experience`, `agent` | Cascode's environment adapter, traces in |

The rows overlap on purpose: a systems map with the `agent` pack is both a knowledge graph and the context of the agent
that maintains it, and the same claims serve both.

## 2. Claims, state and the ledger

### Why "claim" keeps coming back

Every fact on a board must cite a source, so a fact can be stale, disputed or wrong. Then it is really "this source
says X", which is a claim. Graphboard already stores claims; it just does not call them that:

```yaml
items:
  option:
    antv-g6:
      title: AntV G6
      licence: MIT                       # the claim: antv-g6 licence MIT
      proof: {licence: 'stated | material/public/g6.txt:L12 | "MIT License"'}   # what supports it
      was: [{property: version, value: 5.0.0, until: '2026-12-01'}]           # a claim that stopped holding
```

A claim has a subject, a predicate, a value or target, its support (an evidence line: trust, locator, quote), the agent
and activity that made it, and when. In PROV-O terms (W3C, 2013), the claim is an `Entity`, the encoder or person is an
`Agent`, and the observing is an `Activity` that generated it. Graphboard does not need to store claims as separate
records for this to hold: the item, its evidence lines and the ledger line that saved them carry every part.

### A field can hold several claims at once

Today a field holds one value, and a change moves the old value under `was:`. That cannot hold two agents' or two
sources' disagreeing claims side by side (section 5.6). So a field holds one value while its claims agree, and a list of
claims while they do not:

```yaml
items:
  option:
    antv-g6:
      title: AntV G6
      licence:                           # disputed: two current claims, each with who and why
        - {value: MIT, agent: librarian, at: '2026-12-11T15:02',
           proof: 'stated | material/public/g6.txt:L12 | "MIT License"'}
        - {value: Apache-2.0, agent: mapper, at: '2026-12-12T09:40',
           proof: 'recalled | memory:g6-licence | "I think G6 moved to Apache"'}
```

- **One value stays as it is today.** A board with no disagreement reads and writes exactly as now; the list form
  appears only when a second claim with a different value arrives. A second claim with the same value is not a dispute:
  its evidence line is added to `proof`.
- **`check`** lists each disputed field under Questions ("two claims on antv-g6 licence: MIT, Apache-2.0").
- **`recall` and search** match any of the claims and return all of them, each with its agent and trust.
- **The window** renders a disputed field as one line that names both and who made each (section 5.3), never one
  value silently.
- **A decision resolves it:** a person, or a trust function the board allows (librarian §3), picks one. The field goes
  back to a single value; the others go under `was:` with `until`, `rejected_by` and their proof; the `decide` ledger
  line names the winner and the reason. Undo brings the dispute back.

### State is the record of what is so; the ledger is the record of what happened

The owner chose a state-based store. So:

- `board.yaml` stays the original for "what do we hold now", edited by hand or through `edit`.
- `.graphboard/ledger.jsonl` (new) gets one line per operation on the board, in order. It replaces `log.jsonl`, which
  today records decisions but not observations.
- Rebuilding the state from the ledger is a **check**, not how the board is read: replay the ledger onto an empty board
  and compare with `board.yaml`. A difference means a hand edit, which is then saved as an observation by `person`
  (the open point in `architecture.md`, step 2).

One ledger line:

```json
{"seq": 418, "at": "2026-12-11T15:02:11-08:00", "op": "observe", "agent": "librarian",
 "activity": "encode", "cause": 417, "board": "memory",
 "changes": [{"add": "fact", "name": "ortiz-tomorrow", "evidence": "stated | inbox:msg-88:L3 | \"we can come tomorrow\""}],
 "body_hash": "sha256:…", "prev": "sha256:…"}
```

Operations: `observe`, `decide` (approve, reject, same, undo), `act`, `archive`, `restore`, `forget`, `see` (what an
agent's window held when it acted, section 5.4), `settings` (a parameter changed).

**Hash chain (a setting, `ledger.chain`, section 4):** each line's `prev` is the hash of the previous line's `body_hash`
and `prev`, not of its body. That lets `forget` remove a body (section 6) and keep the chain whole: the line stays, with
its `body_hash`, and the body is gone. This is the same idea as Morphogen's evidence file (hash-chained, `--verify
--against COPY`), so the two can be checked the same way.

### Ledger growth: rotation, and compaction only if set

A `see` line for every rendered window makes the ledger grow with every turn. Two settings handle that (section 4),
without breaking the chain:

- **Rotation (on by default; nothing is lost).** The ledger is written in segments, `.graphboard/ledger/000001.jsonl`
  and on, a new one when the current passes `ledger.rotate` (default 50 MB). Each segment's first line has as its `prev`
  the hash of the last line of the one before, so the chain runs across segments and `--verify` reads them in order.
  Closed segments may be compressed. `see` lines go to their own segments (`see-000001.jsonl`) with their own chain;
  an `act` line names the hash of the `see` line it acted on, so "what did the agent know" still resolves.
- **Compaction (off by default, as the owner chose to keep everything).** With `ledger.compact: {see: 90d}`, the
  bodies of `see` lines older than that are dropped and their lines kept, each with its `body_hash`, the same stub
  `forget` leaves. The chain stays whole because it is over `body_hash` and `prev`, never over bodies. Compaction never
  touches `observe`, `decide` or `act` lines.

### Several writers, one order

`board.yaml` is one file and several agents write to it. `storage.py` replaces it atomically today, but with no lock two
writers that read the same state can each save, and the second silently drops the first one's change. So:

- **One writer per board.** Every change goes through the board interface, which applies changes one at a time under a
  lock (`.graphboard/write.lock`): it gives the change the next `seq`, appends the ledger line, then writes
  `board.yaml` atomically. The CLI, MCP and HTTP all call the same interface, so there is no second path to the file.
- **Each change names what it read.** A change carries `based_on`, the `seq` of the state its writer saw (the window's
  `see` line has it). Before applying it, the writer checks only the fields the change touches.
- **A stale write is refused, not merged.** If a field it would replace changed after `based_on`, the change is
  refused with `stale`, the current claims on that field and their `seq`. The agent re-reads and either retries, or adds
  its value as a second claim on the field (section 2, "A field can hold several claims at once"), which then waits for
  a decision. Changes to other fields in the same request are not held back. Adding a new item or a new claim is never
  stale.
- **A hand edit** of `board.yaml` while the board is served is noticed by its fingerprint at the next write, saved as an
  observation by `person` (as above), and counts as a change every later `based_on` must have seen.

## 3. The ontology: a small core and layers around it

The problem the owner named: a graph of everything "can't stop collecting ontologies". The answer used by the OBO
Foundry in biomedicine is layering around a small shared core, not one merged schema. Collecting vocabularies is then a
strength, because each one hangs off the core.

| Layer | What | Where in graphboard | Size |
|---|---|---|---|
| 0. Core | a few distinctions every domain shares | `core.yaml` | about 6 types, 11 relations |
| 1. Operational | claims, agents, actions, the window | `core.yaml` (`prov`, `actions`, `window` parts) | small, fixed |
| 2. Vocabularies | domain terms: Backstage, TOSCA, A2A, schema.org, W3C ORG, BPMN, the design module | packs | as many as boards use |
| 3. A board's own words | terms that grew in the conversation | `ontology:` in `board.yaml` | per board |
| Mappings | "this term matches that one" | SSSOM rows, as claims | grows only where boards meet |

### Layer 0: the core

Six anchor types. A board's items do not have to use them as types; every other type points at one of them with
`is:`. Each anchor maps to the instance's upper ontology, a setting whose default is BFO 2020 (below). The term names
below are from general knowledge; copy the IRIs from `bfo-core.owl` and gist's release before `core.yaml` is written.

```yaml
# core.yaml (proposed)
anchors:
  thing:       {note: "something that exists whole at any moment: a person, a server, a gear, a team",
                match: {bfo: "independent continuant", gist: "Object (approximate)"}}
  process:     {note: "something that happens over time: a run, a meeting, a turn, a step",
                match: {bfo: "process", gist: "Event"}}
  role:        {note: "a part something can play, that other things could play instead: a slot",
                match: {bfo: "role", gist: "(none; close to Category)"}}
  quality:     {note: "a property a thing has: a licence, a voltage, a module size", match: {bfo: "quality"}}
  information: {note: "something about something else: a document, a claim, a plan, a message",
                match: {bfo: "generically dependent continuant", iao: "information content entity"}}
  agent:       {note: "something that acts: a person, a model, a script, an organisation", match: {prov: "Agent"}}
relations:
  partOf:        {labels: [Part of, Contains], affects: target}           # exists
  needs:         {labels: [Needs, Needed by], affects: source}            # exists
  about:         {labels: [About, Described by]}                          # IAO "is about"
  hasRole:       {labels: [Plays, Played by]}                             # thing -> role
  fills:         {labels: [Would fill, Options]}                          # option -> slot; moves here from design
  realizes:      {labels: [Realizes, Realized by]}                        # process -> role, function or plan
  participatesIn: {labels: [Takes part in, Participants]}                 # thing -> process
  provides:      {labels: [Provides, Provided by]}                        # thing -> what it offers others: an API, a service
  derivedFrom:   {labels: [Derived from, Used for]}                       # information -> information (librarian §4)
  supersedes:    {labels: [Replaces, Replaced by]}                        # exists in the memory pack
  sameAs:        {labels: [Same as, Same as]}                             # what `merge` records today as an alias
```

The slot idea from `theory.md` is already this core: a slot is a `role`, an option is a `thing` that could bear it, and
`candidates` (fits, fails, unknown) checks the option's qualities against what the role `requires`. The design module
keeps `parameter`, `port`, `connection` and `catalog`; `slot` and `fills` become core because every vocabulary needs
them.

### The upper ontology: a default, and the others as options

The owner asked for one generic upper ontology, picked as a default, with the others kept as options. The upper
ontology is an instance setting (`ontology.upper`); the six anchors stay graphboard's own and map to whichever is set,
so changing it changes the mappings, not the boards.

| Option | Licence | Size and flavour | Status |
|---|---|---|---|
| **BFO 2020** (default) | CC BY 4.0 (the BFO-2020 repository's README) | about 35 classes; realist, built for science; no class for agents | ISO/IEC 21838-2 standardizes it; the base of the OBO Foundry ontologies |
| gist 14.1.0 | CC BY 4.0; terms used must stay in gist's namespace | about 100 classes; pragmatic, for business and enterprise data | Semantic Arts; released April 2026 |
| gUFO | CC BY 4.0 | a lightweight OWL form of UFO; kinds, roles, relators, events; for knowledge graphs | NEMO, University of Espírito Santo |
| none | | the six anchors alone | |

Why BFO 2020 as the default: it is the one standardized generic upper ontology (ISO/IEC 21838-2), it is small, and the
largest family of open domain ontologies is built on it, so a board that imports one of them lines up without a
mapping. Its gaps for graphboard are an agent class (taken from PROV-O, W3C) and a business flavour, where gist is the
better fit, so gist and gUFO stay options.

The upper mapping is one setting for the whole instance, used for export and interop only. Boards are written against
the six anchors, which are graphboard's own, never against an upper ontology, so no board needs one of its own. This
replaces the per-board default picked on 2026-12-12 (gist for boards that speak `software` or `business`): two boards
that meet would otherwise map the same anchor to different upper terms. The owner approved this simplification with the
review fixes on 2026-12-12. An export that needs a second upper ontology uses mapping claims between the two, like any
other mapping.

Sources, read on 2026-12-12 (some pages through stored copies from September and October 2026):
[BFO-2020 repository](https://github.com/BFO-ontology/BFO-2020), [BFO 2020 on the NCOR wiki](https://www.ncorwiki.buffalo.edu/index.php/BFO_2020),
[gist](https://www.semanticarts.com/gist/), [gist repository](https://github.com/semanticarts/gist),
[gUFO paper](https://arxiv.org/html/2603.20948). The BFO class count and the OBO claim are from general knowledge.

### The ontology catalog and discovery

"Keep a catalog of everything that is available within licensing": the catalog is a board, as the shared catalog
board (`~/Clients/catalog`) already is, and each ontology on it is an option for a slot ("upper ontology", "vocabulary
for organisations", "vocabulary for software"), in the design module's terms. So choosing a vocabulary is `candidates`
on a slot, with licence as one of the slot's `requires`.

```yaml
# on the catalog board (illustrative: the cited file and line are made up)
items:
  slot:
    upper-ontology:
      requires: {licence: {one_of: [CC0-1.0, CC-BY-4.0, CC-BY-SA-4.0, W3C, MIT, BSD-3-Clause, Apache-2.0]}}
  option:
    bfo-2020:
      title: Basic Formal Ontology 2020
      fills: upper-ontology
      licence: CC-BY-4.0
      proof: {licence: 'stated | material/public/bfo-2020-readme.txt:L40 | "Creative Commons Attribution 4.0"'}
      classes: 35
      source: https://github.com/BFO-ontology/BFO-2020
```

- **Discovery** is an adapter over ontology registries: it searches them for a word before a board invents a type,
  and offers matches as options with their licence. Candidates to read first: Linked Open Vocabularies, the OBO
  Foundry registry, Ontobee and BioPortal (named from general knowledge; their licence metadata and terms of use are
  not checked here).
- **The licence filter** is a setting (`ontology.licences`, section 4). An ontology outside it can still be listed,
  shown as not allowed, so the catalog says what exists and why it is not used.
- **Import on use** stays the rule (section 3, "Keeping bloat down"): the catalog lists, a board imports a term when an
  item first uses it.

### Layer 2: a vocabulary is a pack, anchored

A pack already names types and relations, some with a standard `term:`. Two additions:

- each type says `is:` one core anchor (or another type that does);
- each relation says `is:` a core relation, when it is a kind of one.

```yaml
# packs/software/vocabularies/backstage.yaml (proposed)
vocabulary: backstage
prefix: {backstage: "https://backstage.io/docs/features/software-catalog/descriptor-format#"}
types:
  component: {is: thing,       term: "backstage:Component", note: "a piece of software"}
  api:       {is: information, term: "backstage:API",       note: "a boundary that components provide or consume"}
  resource:  {is: thing,       term: "backstage:Resource",  note: "infrastructure a component needs to run"}
  system:    {is: thing,       term: "backstage:System",    note: "components and resources that work together"}
relations:
  providesApi: {is: provides, labels: [Provides, Provided by]}
  consumesApi: {is: needs, labels: [Consumes, Consumed by]}
  dependsOn:   {is: needs, labels: [Depends on, Needed by]}
  ofSystem:    {is: partOf, labels: [Part of, Contains]}
```

`providesApi` maps to a new core relation, `provides`, and not to `about`: `about` is for information that describes
something, and a component does not describe its API, it offers it to others. `provides` is the other half of `needs`
(one thing offers what another needs), which every vocabulary with services, ports or interfaces has, so it belongs in
the core rather than in Backstage's file.

A board's own word (layer 3) that has no `is:` is not an error. `check` lists it under Questions ("what kind of thing
is a `vendor`?"), so the anchor is asked for once, at the moment it is used.

### Mappings are claims

An SSSOM row (subject, predicate, object, confidence, justification) is a claim that two terms match. Graphboard stores
it as one, with evidence, in the board where the two vocabularies meet, or in a mappings board between two boards.

- `skos:exactMatch`: inference crosses it. A query for `org:Organization` also finds `schema:Organization` items.
- `skos:closeMatch`, `broadMatch`, `narrowMatch`, `relatedMatch`: search and recall use them; inference does not.

The business pack's `mappings.sssom.tsv` is carried and not used today; it becomes the first mapping set read this way.

### Keeping bloat down

1. **A board declares its vocabularies** (section 4). Its items may only use their terms, the core's, and its own.
2. **Terms come in on use.** Declaring `schema` does not load schema.org; a type joins the board's ontology when the
   first item uses it (as types are adopted today).
3. **Mappings only where boards meet.** A mapping is written when two boards share data, by the step that joins them,
   with evidence. No mapping project of its own.
4. **Unused vocabularies show.** `check` lists a declared vocabulary that no item uses, so it can be dropped.

## 4. The few parameters a board declares

Today these live in `client.yaml` (`pack`, `modules`, `approve`, `web`, `sources`, `sealed`). The proposal groups them
into six sets. A board declares only what it uses; every set has a default.

| Set | Says | Default |
|---|---|---|
| `speaks` | vocabularies (packs, modules) | `[core]` |
| `sources` | what feeds it: folders, repos, databases, APIs, other boards, streams | none |
| `actors` | who works on it, human or not, in which role, and what each may read and write (section 7) | the person, and the pack's tools |
| `actions` | what it can do in the world | none |
| `keeps` | the window, optional retention habits, the ledger | everything stays, forever; no window |
| `decides` | approval, sealing, who sees it | `approve: add` |

Every board has all six sets. A board read only as a knowledge graph usually leaves `actions` empty and has no
window; the `agent` pack (section 5) brings the vocabulary for the window and actions, whose settings go under
`keeps.window` and `actions`.

```yaml
# a board used as a knowledge graph: the systems map
name: Substrate systems
speaks: [core, design, backstage, tosca]
sources:
  substrate: {folder: ~/Projects/Substrate}
  morphogen: {git: ~/Projects/Morphogen}
actors:
  person:   {may: [observe, decide]}
  mapper:   {kind: model, skill: skills/map, may: [observe], writes: [component, api, slot, fills]}
keeps:
  ledger: {chain: false}
  retention:
    - {match: {stale: true, for: 90d}, do: archive}
decides: {approve: add}
```

The file is `settings.yaml` (decided 2026-12-12), in place of `client.yaml`, a name left from the business-only days.
The rename is code for a later change, with a row in `deprecations.md`; this proposal changes no code.

### Every choice is a setting with a default

The owner: "make anything that can be an option". Each choice the design would otherwise fix is a setting, with a
default in the instance's `graphboard.yaml` (which only the person writes, as `store`, `same` and `recall` are today)
and an override in a board's settings. The defaults are the answers proposed on 2026-12-12.

| Setting | Options | Default |
|---|---|---|
| `ontology.upper` | `bfo-2020`, `gist`, `gufo`, `none` | `bfo-2020`; set once for the instance, not per board; used for export and interop |
| `ontology.licences` | a list of licence ids | open licences that allow redistribution (CC0, CC BY, CC BY-SA, W3C, MIT, BSD, Apache); non-commercial and no-derivatives excluded |
| `ledger.role` | `audit` (the state is the record), `record` (the state is rebuilt from it) | `audit` |
| `ledger.replay_check` | `true`, `false` | `false` |
| `ledger.rotate` | a size, such as `50 MB`, or a line count | `50 MB`; closed segments compressed |
| `ledger.compact` | `none`, or an age per line kind, such as `{see: 90d}` (bodies dropped, lines and hashes kept) | `none` |
| `ledger.chain` | `on`, `off`, `auto` (on when the board is shared or leaves this machine) | `auto` |
| `forget.mode` | `stub` (body gone, line and hash stay), `erase` (the line goes too and the chain is resealed from there, with a note) | `stub`; `erase` allowed for personal data, and always by a person |
| `window.trusted` | sources and agents whose claims render as plain text | the person's own statements and the board's own files; everything else is marked untrusted |
| `window.budget` | `{claims: N}`, `{tokens: N}`, or both | `{claims: 40, tokens: 8000}`: counted in claims, with a rough token estimate as a cap |
| `keeps.retention` | rules (habits), or none | none: keep everything, forever |
| `finished` (a working board's end) | `archive` (whole, with its ledger), `summarize` (summary into a mounted board, then discard), `keep` | `archive` |
| `approve` | `review`, `add`, `auto` | `add` (as today) |
| `decides.actions` (per action) | `ask` (always waits for a person), `allow` (runs without asking), `risk` (by its risk level, section 5.4) | `risk` |
| `exports.backstage` | `true`, `false` | `true` for boards that speak `backstage` |

Actors and adapters are options too, in the same way: the board says which adapter, processor or model fills each role
(section 7), and `candidates` can compare the alternatives.

## 5. The `agent` pack: any board as an agent's context

An agent's context is not a kind of board. It is a pack, a pre-selected ontology set like the existing ones, that any
board can take, plus the interfaces that serve it. Like the `design` module, it adds to a board's own pack rather than
replacing it: a board has it when its settings say `speaks: [..., agent]` (or `modules: [agent]` today), or as soon as
it uses one of its words.

```yaml
# packs/agent/pack.yaml (proposed)
title: Agent
module:
  fields: [pinned, expires, risk, when, effects, params, takenBy]
types:
  goal:        {is: information, note: "something wanted; in every window while open"}
  task:        {is: information, note: "a plan of work toward a goal: status, takenBy; doing it is a process that realizes it"}
  message:     {is: information, note: "something said: who, to whom, when"}
  observation: {is: information, note: "something seen in the world, with when"}
  result:      {is: information, note: "what an action returned"}
  action:      {is: information, note: "a specification of something an agent can do: params, when, effects, risk; each run realizes it"}
  rule:        {is: information, note: "what an action changes, and when; learned and scored"}
  summary:     {is: information, note: "claims compressed into one, derivedFrom them"}
relations:
  takenBy:  {labels: [Taken by, Has taken]}
  addressedTo: {labels: [Addressed to, Received]}
processors:
  window:    {run: scripts/window.py, does: "what one agent sees now, under its budget"}
  retention: {run: scripts/retention.py, does: "the keeps.retention rules: summarize, archive, forget"}
decoders:
  observe:   {run: scripts/observe.py, does: "the window as a Cascode Observation, the actions as candidates"}
```

The memory pack's `goal` and the experience pack's `action` and `rule` would come from this pack, so a memory board or
an experience board takes it instead of defining them again.

### 5.1 What an agent's context is

An agent at a turn sees something and can do something. The `agent` pack makes both explicit, and keeps them as claims:

- **what it sees** is the **window**: a projection of the board under a budget, rendered for that agent;
- **what it can do** is the **action space**: action items with preconditions and effects;
- **what happens** is observed back onto the board as claims, by observers, and reacted to by processors.

This is the same shape as Cascode's environment contract (`cascode/core/env.py`: `observe` returns an `Observation`
with `text`, `fields` and `candidates`; `execute` runs an action). So any board with the `agent` pack can be served as a
Cascode environment, which is one more interface and not a kind of board: `observe` renders the window, `execute` runs an action, and Cascode's action space (risk levels `read`, `write`,
`destructive`; every parameter a finite set or `author: s2`) compiles from the board's action items. Graphboard then
needs no agent loop of its own: Claude Code over MCP, a Cascode cascade, or a person in the UI can each drive the same
board.

### 5.2 The parts, on the board

| Part | On the board | Anchor | Exists today as |
|---|---|---|---|
| Goal | a `goal` item, pinned | information | memory pack's `goal` |
| Event | a `message`, `observation` or `result` item, with time and who | process / information | notes, episode files |
| Participant | an `agent` item with a role | agent | the `who` of a decision |
| Task | a `task` item: status, `takenBy`, `about` a goal | information (a plan, as IAO's plan specification; doing it is a process that `realizes` it) | nothing |
| Action | an `action` item: params, `when`, `effects`, `risk` | information (a specification; each run is an `act` process that `realizes` it) | experience pack's `action` |
| Rule | what an action changes, learned and scored | information | experience pack's `rule` |
| Window | per-agent fields and a projection | (operational) | `recall`, `context`, the session hook |
| Summary | a claim `derivedFrom` the claims it replaces | information | nothing |

### 5.3 The window

Each claim gets four window fields. Two are judgments, saved on the item like any claim and gated by approval; two are
runtime, kept per agent in `.graphboard/windows/<agent>.json` and not in `board.yaml`:

| Field | Set by | Kept |
|---|---|---|
| `pinned` | a person or an agent allowed to | on the item |
| `expires` | whoever adds the claim, or a retention rule | on the item |
| `salience` (0 to 1) | processors (a librarian, a decision model), named under `scores:` | window state |
| `seen` (last turn it was shown or cited) | the window itself | window state |

The window is computed at each turn:

1. **Always in:** the goal, open tasks of this agent, pinned claims.
2. **Ranked in,** until the budget is spent: `recall` against the latest event (by words, along links, with embeddings
   when set), times salience, times recency. These are the scores `recall.py` already computes, plus two factors.
3. **Mounted boards:** a board used as context can name other, long-lived boards (memory, concepts, a systems map) under `sources`.
   Their claims enter the window by reference (`memory:ortiz-plumbing`), never copied, so the knowledge graph stays the
   original and the working board stays small.
4. **Rendered** by a decoder for the reader: text for a language model, `fields` and `candidates` for a decision model,
   a panel for a person.

```yaml
keeps:
  window:
    assistant: {budget: {claims: 40, tokens: 6000}, always: [goal, pinned, open tasks], rank: [recall, salience, recency],
                mounts: [memory, concepts], render: text}
    decider:   {budget: {claims: 40}, render: fields}
```

What the assistant would see (rendered as text):

```
Goal: get the kitchen leak fixed this week (pinned)
Task t-3, yours: book a plumber
Said: user, 15:01, "the leak is worse, can someone come tomorrow?"
From inbox (untrusted, quoted): Ortiz Plumbing, "we can come tomorrow 8 to 10" [stated | inbox:msg-88:L3]
Known: memory:ortiz-plumbing, used in March, "fast, fair price" [stated | notes/2026-03-14.md:L6]
You can: reply(text) · book(plumber: ortiz | lakeview) [write, waits for approval] · note(words)
```

**Untrusted claims are marked.** Each claim in a rendered window carries its trust and source. A claim whose evidence
is `inferred` or `recalled`, or whose source is not trusted (mail, a web page, another board's agents, anything an
adapter brought in), is rendered as quoted data under its source, never as plain text the agent could read as an
instruction (the `From inbox` line above). A decoder for a decision model passes the same marks as fields. Which sources count as trusted is a setting,
`window.trusted` (section 4); the default is the person's own statements and the board's own files.

Each rendered window is recorded in the ledger as a `see` line with the claim ids and a hash of the text. Then "what
did the agent know when it did that?" has an answer, which Cascode's traces and any later audit need.

### 5.4 The action space

An action is an item. Its fields reuse what exists where they can: `requires` (as on slots), `risk` (Cascode's three
levels), parameters with finite candidates.

```yaml
items:
  action:
    book:
      title: Book a plumber
      risk: write
      params:
        plumber: {select: 'SELECT ?choice WHERE { ?choice mk:type "option" ; mk:fills item:plumber-slot }'}
        when:    {select: 'SELECT ?choice WHERE { ?offer mk:type "offer" ; mk:by ?plumber ; mk:at ?choice }',
                  params: [plumber]}
      when:                                                          # precondition: a SPARQL ASK, as in queries.yaml
        ask: 'ASK { ?task mk:type "task" ; mk:about item:kitchen-leak ; mk:status "open" }'
      effects:                                                       # what it is expected to change
        - {add: booking, with: {by: "@plumber", at: "@when"}}
        - {set: {item: t-3, status: done}}
      runs: {adapter: calendar, op: create_event}                    # the adapter that does it (section 8)
      evidence: ['stated | the user | "book whoever can come first"']
```

- **Preconditions and candidates are SPARQL**, in the form `queries.yaml` already uses (`answers.py`): `ask` for a
  precondition, `select` returning `?choice` for a parameter's candidates, `params` bound from the action's other
  parameters (`?plumber` above). An ASK that finds nothing says no, as `answers.py` documents. `expr.py` was the
  other option; it stays for values that follow from other values, because it cannot say "there is a task that ...".
- **Running an action** is the `act` operation: check `when`, resolve parameters, apply the board's approval setting by
  risk (`read` runs; `write` and `destructive` wait unless the owner allowed that action with `decides.actions: {name:
  allow}`, and an action set to `ask` always waits; `architecture.md` rule 6),
  call the adapter, observe its result back as claims, and write one `act` ledger line with its cause.
- **Predicted against observed:** the `effects` are a prediction. The experience pack already learns, by counting, what
  each action changes and scores it on held-back episodes. Here it compares `effects` with what was observed, which
  makes the "intended against observed" drift of `librarian-proposal-2026-12-10.md` §5 a board-level check.
- **Small for the main agent:** a board can give its main agent two or three actions and leave the rest to
  processors, as the librarian proposal suggests (`note` and `ask` for memory).

### 5.5 Observers and processors on a board

Both are pack tools today (`encoders`, `processors`); a board names them under `actors` with a trigger (section 7
frames all of them as one actor network):

```yaml
actors:
  user:      {kind: person, may: [observe, decide]}
  assistant: {kind: model, model: claude-code/sonnet, may: [observe, act], writes: [message, task, note],
              reads: window:assistant}
  inbox:     {kind: observer, adapter: gmail, on: [poll 10m], writes: [message]}
  librarian: {kind: processor, run: packs/memory/scripts/librarian.py, on: [added message, added note],
              writes: [fact, hypothesis, sameAs], scores: [salience], depth: 2}
```

- `on:` is the trigger: a claim of a type added, a source changed (`watch`), a schedule, a window over budget.
- `depth:` bounds a chain (a processor's write that triggers another); `architecture.md` asks for this and it is not
  built. Each write names its cause, and a repeat changes nothing.
- `writes:` and `reads:` are the `allowed` operation, enforced in the board interface, per agent.
- `scores:` sets window state (salience), which is not a claim, changes nothing on the board and needs no approval.

### 5.6 Many agents on one board

One shared board is the blackboard of `architecture.md`. Agents coordinate through claims, not through each other:

- **Tasks are claims.** An agent takes one by adding `takenBy: <agent>`; the approval check refuses a second taker. A
  handoff (Cascode's `HandoffPacket`) is a claim on the task, addressed to the next agent or a person.
- **Each agent has its own window** over the same state. A planner's window holds goals and open tasks; a worker's,
  its task and the claims it touches; a critic's, the worker's recent claims.
- **Disagreement stays side by side.** Two agents' conflicting claims are both kept on the same field, each with its
  agent and evidence (section 2, "A field can hold several claims at once"); a person or a trust function (librarian
  §3) decides, and the loser goes under `was:`.
- **Nothing grades itself.** A board may host critics, but a judge of the agents' own work (Morphogen) reads exported
  claims and runs as another user; it is never one of the board's `actors`. The owner's segregation rule applies here
  unchanged.

```yaml
# a board made for one task, with the agent pack and three agents
name: Kitchen leak
speaks: [core, agent, home]          # `home` is illustrative: no such pack exists
sources: {memory: {board: ../memory}, inbox: {adapter: gmail, read_only: true}}
actors:
  user:    {kind: person, may: [observe, decide, act]}
  planner: {kind: model, model: claude-code/sonnet, on_behalf_of: pete, writes: [task, goal], reads: window:planner}
  worker:  {kind: model, model: claude-code/haiku, writes: [message, result], may: [act], reads: window:worker}
  critic:  {kind: model, model: claude-code/sonnet, writes: [review], reads: window:critic}
actions: [reply, book, note]
keeps:
  window:
    planner: {budget: {claims: 30, tokens: 4000}, always: [goal, open tasks]}
    worker:  {budget: {claims: 40, tokens: 6000}, always: [my tasks], mounts: [memory]}
    critic:  {budget: {claims: 20, tokens: 3000}, always: [results since last review]}
  retention:
    - {match: {type: message}, after: board closed, do: summarize}
    - {match: {type: [message, result]}, after: 30d, do: archive}
  ledger: {chain: true}
decides: {approve: add, actions: {book: ask}}
```

### 5.7 A working board's life

Some boards are made for one conversation, task or run (a working board) and live as long as it. When it closes,
the `finished` setting applies (default `archive`). With `summarize`, events are summarized into the mounted memory
board (a reviewed step, as `theory.md` asks for moving client lessons
into `mine`), and the working board is archived whole. Its ledger stays, so the run can be replayed or audited. A
long-lived board with the `agent` pack, such as the memory board or a systems map its agent maintains, has no end and keeps
everything unless it has retention habits (section 6).

## 6. Forgetting and archiving, as operations

Nothing about retention has to be defined up front: by default a board keeps everything, forever (decided with the
owner, 2026-12-12). What an agent must manage is its window, because a model's context is limited; the board itself
is not. Five operations, all ledgered, all available on the CLI, MCP and HTTP:

| Operation | What it does | Undo | Ledger |
|---|---|---|---|
| `evict` | leaves the window; stays on the board | automatic, next turn | nothing (window state only) |
| `supersede` | a new claim replaces an old one; the old goes under `was:` | edit | `observe` |
| `summarize` | one claim `derivedFrom` many; the many are archived | `restore` | `observe` + `archive` |
| `archive` | leaves the board's state; kept in `.graphboard/archive/`, still citable by id | `restore` | `archive` |
| `forget` | the claim and its body are removed everywhere, including the ledger body and the archive | none | `forget` (the line keeps only its `body_hash`) |

- `forget` is what "off the record" and a request to delete need. With `forget.mode: stub` (the default) the hash
  chain stays whole (section 2); with `erase` the line goes too and the chain is resealed from that point, with a note
  that says so. An erase is always a person's decision: no agent, adapter or retention rule can erase, whatever the
  board's approval setting, because after an erase the chain can no longer prove that nothing else was removed.
- Every operation an agent takes reaches only what it may write. Pinned claims and another agent's goals and tasks
  are not its to archive, summarize or propose to forget; it can only leave them out of its own window.
- A claim that cites an archived claim still resolves; one that cites a forgotten claim becomes a question ("this rested
  on something that was forgotten").

### Who may do which: split by whether it can be undone

| Operation | An agent | A person |
|---|---|---|
| window: `evict`, ranking, salience | freely, in its own window; attention changes nothing on the board | can pin, unpin and evict too |
| `supersede` | under the board's approval setting, as any change today | yes |
| `archive`, `summarize` | on its own, whatever the approval setting, because `restore` brings it back, but only claims it may write (its `writes:`); never pinned claims, and never another agent's goals or tasks; the ledger and the Archive section show it | yes |
| `forget` | may only propose; the proposal waits in Review under the board's approval setting | yes |
| `erase` (`forget.mode: erase`) | never | always, and only a person |

### Retention rules are optional habits

A board needs no retention rules. A rule (`keeps.retention`: `match` on type, age, stale, unused for, a flag; `do` one
of the operations) is a habit, written by the person, or proposed by an agent when it notices a pattern, such as old
drafts it never reads. A proposed rule goes through Review like any change; once accepted it runs on a schedule or at
board close and writes what it did to the ledger. A rule acts with the authority of whoever accepted it, within the
table above: a rule that forgets runs only once a person has accepted it, and no rule can erase.

```yaml
keeps:
  retention:          # optional; none means keep everything
    - {match: {type: draft, unused_for: 60d}, do: archive, proposed_by: librarian, accepted_by: pete}
```

## 7. Actors: an actor network

The owner: "Adapters, processors, etc might be best as an actor network framing". In actor-network theory (Latour,
Callon, Law) people and things that act are described on the same footing, and what something is follows from what it
is connected to. That fits graphboard: a person approving, a script encoding, a decision model typing and a language
model planning all do the same few things to a board, observe, decide or act, and the ledger records them alike.

- **Actors are declared in settings; the actors board is a view of them.** Each board's `actors:` (section 4) is
  the source for that board, and the instance's `graphboard.yaml` names the people and their keys (below). The
  instance's **actors board** is built from those settings and the ledger and is not edited by hand: an edit made in
  the Actors area writes to the settings file it came from. On it every actor is an item of the core anchor `agent`
  (PROV-O's `prov:Agent`): people, models, adapters, processors, observers, Cascode cascades, the judge (which reads
  exports and writes nothing to a board). Its kind (`person`, `model`, `adapter`, `processor`, `observer`) is a
  property, not a separate type, so they sit on one footing.
- **The network is the links between them and boards:** `reads`, `writes`, `triggers` (this actor's write starts that
  one), `actedOnBehalfOf` (PROV-O: a model acting for a person), `fills` (the actor fills a role, such as "same-or-new
  decider"). `reads`, `writes` and `actedOnBehalfOf` come from board settings; `triggers` from the `on:` settings
  and the ledger's `cause`. The actors board is then the graph of the system itself, which the self board and Morphogen's catalog
  already describe in part.
- **PROV-O covers the rest:** each ledger line is a `prov:Activity` by an actor (`prov:wasAssociatedWith`), the claims it
  saved are `prov:Entity`s that `prov:wasGeneratedBy` it, and the claims it read are `prov:used`. The ledger is a PROV
  record without any extra store.
- **Actors are options.** Each role an actor plays is a slot ("encoder for PDFs", "same-or-new decider", "planner for
  this board"), and the rule, script, decision model or language model that could fill it are options, compared with
  `candidates` and, where it matters, judged by Morphogen. `theory.md` already says each role is a slot with options;
  this puts the actors themselves in the graph so the choice can be computed. The slots and their options live on an
  ordinary board (the catalog); the view links each actor to the slot it fills.
- **What an actor may do** is the `allowed` operation, read from its `reads` and `writes` links, enforced in the board
  interface. A board's `actors` setting (section 4) is its slice of the network.

```yaml
# the source: kitchen-leak/settings.yaml (section 5.6), and memory/settings.yaml
actors:
  planner:   {kind: model, model: claude-code/sonnet, on_behalf_of: pete, writes: [task, goal], reads: window:planner}
# memory/settings.yaml
actors:
  librarian: {kind: processor, on: [added message, added note], writes: [fact, hypothesis, sameAs], scores: [salience]}
```

```yaml
# the view the actors board shows, built from every board's settings and the ledger (not edited by hand)
items:
  agent:
    pete:        {title: Pete, kind: person, source: graphboard.yaml}
    planner:     {title: Planner, kind: model, model: claude-code/sonnet, actedOnBehalfOf: pete,
                  reads: kitchen-leak, writes: kitchen-leak, fills: planner-role, source: kitchen-leak/settings.yaml}
    gmail:       {title: Gmail adapter, kind: adapter, reads: inbox, writes: kitchen-leak, triggers: librarian}
    librarian:   {title: Librarian, kind: processor, reads: kitchen-leak, writes: memory, fills: same-or-new-role,
                  source: memory/settings.yaml}
    morphogen:   {title: Morphogen judge, kind: processor, reads: exports}
```

### Who is calling: identity comes from the connection

`allowed` means nothing if a caller can name any actor. Today the MCP server's HTTP mode has no authentication of its
own (`mcp_server.py`: "a reverse proxy in front owns it"), so a caller could claim to be any actor. The rule: an actor
name inside a request is never trusted; the board interface takes the actor from how the caller connected, and the
ledger's `agent` is that actor.

| Surface | How the actor is known |
|---|---|
| CLI | the person who runs it, named in `graphboard.yaml` (`people: {pete: {os_user: pete}}`); a script the person runs acts as the person unless started with `--actor NAME` for an actor that `actedOnBehalfOf` them |
| MCP over stdio | fixed when the server starts: `mcp_server.py FOLDER --actor planner`, in the client's MCP config that the person writes; tool calls carry no actor |
| MCP over HTTP | a key per actor, sent as a bearer token; the server keeps only the key's hash (`.graphboard/keys`, mode 600) and maps it to the actor. A person makes and revokes keys (`graphboard key add planner`, `key revoke`). No key, no call; binding beyond 127.0.0.1 without keys is refused. A proxy in front may still add its own sign-in |
| Cascode's environment adapter | connects over MCP, stdio or HTTP, so it is the actor of that connection; a cascade whose System 1 and System 2 should be told apart uses two keys |
| HTTP UI (the dashboard) | the person, on 127.0.0.1 as today; on a shared host, the proxy's signed-in user, mapped to a person in `graphboard.yaml` |

Keys never go in a board, a settings file or the ledger; a ledger line records the actor and the key's id. This covers
reads too: the window and `search` return only what the connection's actor may read.

## 8. Adapters: encoding, decoding, formatting

The owner's "interchange operations" are adapters, a word that covers both directions: encoding a source into claims,
and decoding or formatting claims into another format. They are `architecture.md`'s adapters, and actors in the
network above. One adapter is one source kind's or one format's:

| Direction | Operation | Today |
|---|---|---|
| in | `list`, `read`, `locate` (a locator with a fingerprint), `changed(since)` | folders and git repos (`sources.py`) |
| in | encode: source to claims in the board's vocabulary, each with its locator | pack encoders, the Cognee extractor, `python_map.py` |
| out | decode or format: board to a format (Turtle, JSON lines, Backstage files, SSSOM, a report) | `export`, `render`, pack decoders |
| out | act: change the source (create an event, write a row) | nothing |

Locators per kind, so a claim can be checked and marked stale later: `path:L10-L14@sha`, `repo@commit:path`,
`table:key@rowhash`, `api:id@etag`, `board:item@hash` (another board), `mcp:server/resource@etag`.

Where a source already has an MCP server, the adapter wraps it. A board is itself a source for other boards (the
`board:` locator), which is how boards join into the graph of everything without copying: a claim on one board cites
an item of another, and a mapping row joins their vocabularies where they meet.

```yaml
sources:
  shop:   {adapter: postgres, url_env: SHOP_PG, tables: [orders, customers], speaks: schema}
  notes:  {folder: ~/notes}
  memory: {board: ../memory}
  repo:   {git: ~/Projects/Cascode}
```

## 9. Backstage: one vocabulary and an export

Backstage's catalog format stays where it carries weight and stops being the schema of everything:

- **A vocabulary** (`backstage`, section 3), anchored to the core, for boards that map software. TOSCA and A2A agent
  cards are its neighbours, mapped to it only where a board uses both.
- **An encoder** that reads existing `catalog-info.yaml` files into a board, each claim citing its line.
- **A decoder** that writes `catalog-info.yaml` for Morphogen. `interface.md` already records this answer to Morphogen:
  "the Backstage files are an export from graphboard's own store, a small function that does not exist yet".
- **What Backstage cannot say lives in the core**, not in `spec.*` keys: a slot is a `role`, an option `fills` it,
  `lifecycle: candidate` is a claim about the option (a status), not a type. The export writes these back into
  Backstage's shape (`type: role`, `lifecycle: candidate`) for Morphogen until Morphogen reads something else.

## 10. The surfaces: CLI, MCP, HTTP and the UI

What exists today, what is missing and the build order with its acceptance criteria are in
[`boards-build-plan-2026-12-12.md`](boards-build-plan-2026-12-12.md).

### Exposure: every operation on all three surfaces

| Operation | CLI | MCP tool | HTTP |
|---|---|---|---|
| observe | `edit` (exists) | `edit`, `remember`, `note` (exist) | `POST /c/<b>/act`, the content screen's controls (exists) |
| decide | `review`, `undo` (exist) | none: decisions stay a person's | `POST /c/<b>/review` (exists) |
| ask | `find`, `context`, `query`, `impact` (exist) | `search`, `context`, `query` (exist) | `GET /c/<b>/cms.json` (exists) |
| window | `window FOLDER AGENT` | `window` (replaces the session hook's summary) | `GET /c/<b>/window/<agent>` |
| act | `act FOLDER ACTION JSON` | one tool per action, generated from the action items | `POST /c/<b>/actions/<action>` (not `/act`, which is the content screen's controls) |
| observe/execute as an environment | | `observe`, `execute` | `POST /c/<b>/v1/env/{observe,execute}` |
| archive, restore, forget, summarize | `archive`, `restore`, `forget`, `summarize` | `archive`, `summarize` (forget stays a person's) | `POST /c/<b>/keep` |
| ledger | `ledger FOLDER [--verify] [--since N]` | `ledger` (read only) | `GET /c/<b>/ledger` |
| settings | `settings FOLDER` | `overview` shows them | `GET /c/<b>/settings` |

### The top level: Ontologies, Actors, Boards, and Review across them

Today the dashboard's top level is a list of boards; vocabularies and actors show only inside each board. The owner
put "ontology management and discovery and mapping" at the top, "along with the actors that interface". Proposed top
level, three areas and one queue:

1. **Ontologies.** Every vocabulary and pack in use, with its licence, its anchor mappings and which boards speak it.
   **Discovery:** search the catalog and outside registries for a word before a type is invented, with matches shown as
   options and their licence (allowed, or not and why). **Mappings:** between vocabularies, with kind (`exactMatch`,
   `closeMatch`), confidence, evidence and whether each is confirmed or waiting. The upper ontology setting lives here.
2. **Actors.** The actor network (section 7) as a list and a graph: every person, model, adapter, processor and
   observer; for each, the boards it reads and writes, its interface (CLI, MCP, Cascode's environment adapter, the
   content screen), the role it fills and its alternatives, its last activity from the ledger, and anything of its
   waiting in Review.
3. **Boards.** As now, each showing the packs it speaks and the actors attached to it; opening one goes to its content
   screen.
4. **Review** cuts across the three: new types, proposed mappings, a new actor or a change to what one may do, and the
   boards' held changes land in one queue, each tagged with where it came from.

### The content screen (`cms.html`)

A section appears only when the board uses what it shows, as module sections do today, so a plain knowledge graph board
looks as it does now.

- **Types** gains an "Is a" column (the core anchor) and a **Vocabularies** card: what the board speaks, how many items
  use each, and the unanchored words as questions.
- **History** (new, every board): the ledger as a timeline, filterable by agent and operation; each line opens what it
  changed; "what did we hold on date X" rebuilds the board on demand from the ledger's changes up to that line,
  whatever `ledger.replay_check` says (that setting only runs the routine comparison with `board.yaml`). A forgotten
  claim shows there as a stub, "forgotten on <date> by <who>", with its `body_hash` and no body; an archived one shows
  as archived, with a link to restore. The chain's check result on top.
- **Window** (boards with the `agent` pack): per agent, what is in the window now, why (always, ranked, mounted), the budget used, and
  buttons to pin, unpin and evict. The rendered text below it, exactly as the agent sees it.
- **Actors** (every board): each actor attached to this board, its role, what it may read and write, its trigger, its last writes.
- **Actions** (boards with actions): each action, whether its precondition holds now, its candidates, its risk, a Run
  button that goes through approval; past runs with predicted against observed effects.
- **Archive**: what left the board, when and by which rule, with Restore; forgotten claims show only as "forgotten on
  date by person".
- **Mappings** (boards with more than one vocabulary): the mapping claims, with their kind and evidence.
- **Settings** shows the six parameter sets, read only for agents, editable by the person.
- The **chat** beside the board becomes one participant's view: it shows that agent's window, so the person sees what
  the model sees.

## 11. Decisions (2026-12-12) and what is still open

The owner's answers, as settings with defaults (section 4): "make anything that can be an option".

| Question | Decided | Default |
|---|---|---|
| Upper ontology | one generic one as the default, the rest kept in a licence-filtered catalog; one mapping for the whole instance, for export and interop (this replaces the earlier per-board gist default) | BFO 2020 (CC BY 4.0, ISO/IEC 21838-2); gist and gUFO (CC BY 4.0) as options |
| The ledger's weight | a setting | an audit log beside the state; replay check off |
| Hash chain | a setting | `auto`: on for boards that are shared or leave this machine |
| Forget | a setting | `stub` (body gone, line and hash stay); `erase` for personal data that must go, always by a person |
| The settings file | `settings.yaml` in place of `client.yaml` | |
| Retention | nothing up front; keep everything by default; an agent manages its window freely, archives on its own, proposes forgets; erase is a person's; rules are optional habits, proposed rules go through Review | no rules |
| The window's budget | a setting | counted in claims, with a token estimate as a cap |
| A working board's end | a setting | archived whole, with its ledger |
| "Interchange operations" | named **adapters**, for encoding, decoding and formatting | |
| Adapters, processors, models, people | one **actor network** (section 7) | |
| Morphogen | keeps reading the Backstage files graphboard exports, for now; revisit once the core is in place | `exports.backstage: true` |
| The top level | Ontologies, Actors, Boards, with Review across them (section 10) | |

Still open:

1. **Names:** "speaks" and "keeps" for the two parameter sets.

# Boards: one kind, used as a knowledge graph or as an agent's context (design proposal, 2026-12-11)

Status: a proposal, written from a conversation with the owner on 2026-12-11. Nothing here is built unless section 9
says so. Revised on 2026-12-12 after the owner agreed there is one kind of board (below). It extends `architecture.md` (the blackboard) and `theory.md` (parts, slots, options), and picks up the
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

The owner asked for the agent-context part to be designed ("i'm not sure what exactly it would look like for an agent
context... design."). Section 5 is that design: an `agent` pack that any board can take, not a separate kind of board.
Everything else is a proposal too, to accept, change or drop.

## 1. The idea in six lines

1. A **board** holds **claims**: "this source says this about that". Items are bundles of claims.
2. The board's **state** (`board.yaml`) is the current set of claims; the graph files are a projection of it.
3. A **ledger** beside the state records every change: who observed or decided what, caused by what. It can be
   hash-chained.
4. Each board declares **a few parameters**: what it speaks, what feeds it, who works on it, what it can do, what it
   keeps, and who decides.
5. There is **one kind of board**. What a board is used for comes from two choices: its **packs** (pre-selected
   ontology sets, as `software`, `business`, `memory` and `experience` are today) and its **interfaces** (how something
   reaches it). Add the `agent` pack to any board and it can be an agent's context, with no copied data.
6. Every board speaks a small **shared core**, so boards with different vocabularies still link up.

### Every board has the same parts

| Part | Does | Today |
|---|---|---|
| Channels | where inputs come from: files, repos, databases, APIs, messages, other boards | `sources.py`, notes, fetch |
| Encoders | turn an input into claims in the board's vocabulary | pack encoders, `extract.py` |
| Processors | read claims, write claims or answers, on a trigger | pack processors, `same.py`, `compat.py` |
| Actors | change something outside the board | nothing yet (section 5.4) |
| Decoders | turn claims into an output for a reader | `export`, `render`, `context` |

What differs from board to board is not these parts but which packs it speaks and which interfaces it is used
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

**Hash chain (optional, `ledger: {chain: true}`):** each line's `prev` is the hash of the previous line's `body_hash`
and `prev`, not of its body. That lets `forget` remove a body (section 6) and keep the chain whole: the line stays, with
its `body_hash`, and the body is gone. This is the same idea as Morphogen's evidence file (hash-chained, `--verify
--against COPY`), so the two can be checked the same way.

## 3. The ontology: a small core and layers around it

The problem the owner named: a graph of everything "can't stop collecting ontologies". The answer used by the OBO
Foundry in biomedicine is layering around a small shared core, not one merged schema. Collecting vocabularies is then a
strength, because each one hangs off the core.

| Layer | What | Where in graphboard | Size |
|---|---|---|---|
| 0. Core | a few distinctions every domain shares | `core.yaml` | about 6 types, 10 relations |
| 1. Operational | claims, agents, actions, the window | `core.yaml` (`prov`, `actions`, `window` parts) | small, fixed |
| 2. Vocabularies | domain terms: Backstage, TOSCA, A2A, schema.org, W3C ORG, BPMN, the design module | packs | as many as boards use |
| 3. A board's own words | terms that grew in the conversation | `ontology:` in `board.yaml` | per board |
| Mappings | "this term matches that one" | SSSOM rows, as claims | grows only where boards meet |

### Layer 0: the core

Six anchor types. A board's items do not have to use them as types; every other type points at one of them with
`is:`. Each anchor maps to an upper ontology instead of committing to one (BFO 2020 and gist are the two candidates;
the term names below are from general knowledge and need checking against each before `core.yaml` is written).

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
  realizes:      {labels: [Realizes, Realized by]}                        # process -> role or function
  participatesIn: {labels: [Takes part in, Participants]}                 # thing -> process
  derivedFrom:   {labels: [Derived from, Used for]}                       # information -> information (librarian §4)
  supersedes:    {labels: [Replaces, Replaced by]}                        # exists in the memory pack
  sameAs:        {labels: [Same as, Same as]}                             # what `merge` records today as an alias
```

The slot idea from `theory.md` is already this core: a slot is a `role`, an option is a `thing` that could bear it, and
`candidates` (fits, fails, unknown) checks the option's qualities against what the role `requires`. The design module
keeps `parameter`, `port`, `connection` and `catalog`; `slot` and `fills` become core because every vocabulary needs
them.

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
  providesApi: {is: about, labels: [Provides, Provided by]}
  consumesApi: {is: needs, labels: [Consumes, Consumed by]}
  dependsOn:   {is: needs, labels: [Depends on, Needed by]}
  ofSystem:    {is: partOf, labels: [Part of, Contains]}
```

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
| `agents` | who works on it, in which role, and what each may read and write | the person, and the pack's tools |
| `actions` | what it can do in the world | none |
| `keeps` | the window, retention, archive, forgetting, the ledger | everything stays; no window |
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
agents:
  person:   {may: [observe, decide]}
  mapper:   {kind: model, skill: skills/map, may: [observe], writes: [component, api, slot, fills]}
keeps:
  ledger: {chain: false}
  retention:
    - {match: {stale: true, for: 90d}, do: archive}
decides: {approve: add}
```

The file's name (`client.yaml`, `board.yaml`'s `settings:`, or a new `board.settings.yaml`) is left to the owner, as
`deprecations.md` already notes for `client.yaml`.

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
  task:        {is: process, note: "work toward a goal: status, takenBy"}
  message:     {is: information, note: "something said: who, to whom, when"}
  observation: {is: information, note: "something seen in the world, with when"}
  result:      {is: information, note: "what an action returned"}
  action:      {is: role, note: "something an agent can do: params, when, effects, risk"}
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
| Task | a `task` item: status, `takenBy`, `about` a goal | process | nothing |
| Action | an `action` item: params, `when`, `effects`, `risk` | role (a part the world lets us play) | experience pack's `action` |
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
| `salience` (0 to 1) | processors (a librarian, a decision model) | window state |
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
    assistant: {budget: 6000 tokens, always: [goal, pinned, open tasks], rank: [recall, salience, recency],
                mounts: [memory, concepts], render: text}
    decider:   {budget: 40 claims, render: fields}
```

What the assistant would see (rendered as text):

```
Goal: get the kitchen leak fixed this week (pinned)
Task t-3, yours: book a plumber
Said: user, 15:01, "the leak is worse, can someone come tomorrow?"
Known: Ortiz Plumbing can come tomorrow 8 to 10 [stated | inbox:msg-88:L3]
Known: memory:ortiz-plumbing, used in March, "fast, fair price" [stated | notes/2026-03-14.md:L6]
You can: reply(text) · book(plumber: ortiz | lakeview) [write, waits for approval] · note(words)
```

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
        plumber: {from: "type: option, fills: plumber-slot"}       # candidates come from a board query
        when:    {from: "offers of the chosen plumber"}
      when: [{exists: {type: task, about: kitchen-leak, status: open}}]   # precondition; syntax to settle
      effects:                                                       # what it is expected to change
        - {add: booking, with: {by: "@plumber", at: "@when"}}
        - {set: {item: t-3, status: done}}
      runs: {adapter: calendar, op: create_event}                    # the adapter that does it (section 7)
      evidence: ['stated | the user | "book whoever can come first"']
```

- **Running an action** is the `act` operation: check `when`, resolve parameters, apply the board's approval setting by
  risk (`read` runs; `write` and `destructive` wait unless the owner allowed that action; `architecture.md` rule 6),
  call the adapter, observe its result back as claims, and write one `act` ledger line with its cause.
- **Predicted against observed:** the `effects` are a prediction. The experience pack already learns, by counting, what
  each action changes and scores it on held-back episodes. Here it compares `effects` with what was observed, which
  makes the "intended against observed" drift of `librarian-proposal-2026-12-10.md` §5 a board-level check.
- **Small for the main agent:** a board can give its main agent two or three actions and leave the rest to
  processors, as the librarian proposal suggests (`note` and `ask` for memory).

### 5.5 Observers and processors

Both are pack tools today (`encoders`, `processors`); a board names them under `agents` with a trigger:

```yaml
agents:
  user:      {kind: person, may: [observe, decide]}
  assistant: {kind: model, model: claude-code/sonnet, may: [observe, act], writes: [message, task, note],
              reads: window:assistant}
  inbox:     {kind: observer, adapter: gmail, on: [poll 10m], writes: [message]}
  librarian: {kind: processor, run: packs/memory/scripts/librarian.py, on: [added message, added note],
              writes: [fact, hypothesis, sameAs, salience], depth: 2}
```

- `on:` is the trigger: a claim of a type added, a source changed (`watch`), a schedule, a window over budget.
- `depth:` bounds a chain (a processor's write that triggers another); `architecture.md` asks for this and it is not
  built. Each write names its cause, and a repeat changes nothing.
- `writes:` and `reads:` are the `allowed` operation, enforced in the board interface, per agent.

### 5.6 Many agents on one board

One shared board is the blackboard of `architecture.md`. Agents coordinate through claims, not through each other:

- **Tasks are claims.** An agent takes one by adding `takenBy: <agent>`; the approval check refuses a second taker. A
  handoff (Cascode's `HandoffPacket`) is a claim on the task, addressed to the next agent or a person.
- **Each agent has its own window** over the same state. A planner's window holds goals and open tasks; a worker's,
  its task and the claims it touches; a critic's, the worker's recent claims.
- **Disagreement stays side by side.** Two agents' conflicting claims are both kept, each with its agent; a person or a
  trust function (librarian §3) decides, and the loser goes under `was:`.
- **Nothing grades itself.** A board may host critics, but a judge of the agents' own work (Morphogen) reads exported
  claims and runs as another user; it is never one of the board's `agents`. The owner's segregation rule applies here
  unchanged.

```yaml
# a board made for one task, with the agent pack and three agents
name: Kitchen leak
speaks: [core, actions, home]
sources: {memory: {board: ../memory}, inbox: {adapter: gmail, read_only: true}}
agents:
  user:    {kind: person, may: [observe, decide, act]}
  planner: {kind: model, model: claude-code/sonnet, writes: [task, goal], reads: window:planner}
  worker:  {kind: model, model: claude-code/haiku, writes: [message, result], may: [act], reads: window:worker}
  critic:  {kind: model, model: claude-code/sonnet, writes: [review], reads: window:critic}
actions: [reply, book, note]
keeps:
  window:
    planner: {budget: 4000 tokens, always: [goal, open tasks]}
    worker:  {budget: 6000 tokens, always: [my tasks], mounts: [memory]}
    critic:  {budget: 3000 tokens, always: [results since last review]}
  retention:
    - {match: {type: message}, after: board closed, do: summarize}
    - {match: {type: [message, result]}, after: 30d, do: archive}
  ledger: {chain: true}
decides: {approve: add, actions: {book: ask}}
```

### 5.7 A working board's life

Some boards are made for one conversation, task or run (a working board) and live as long as it. When it closes,
retention runs:
events are summarized into the mounted memory board (a reviewed step, as `theory.md` asks for moving client lessons
into `mine`), and the working board is archived whole. Its ledger stays, so the run can be replayed or audited. A
long-lived board with the `agent` pack, such as the memory board or a systems map its agent maintains, has no end; its
retention rules run on a schedule instead.

## 6. Forgetting and archiving, as operations

Five operations, all ledgered, all available on the CLI, MCP and HTTP, all subject to the approval setting:

| Operation | What it does | Undo | Ledger |
|---|---|---|---|
| `evict` | leaves the window; stays on the board | automatic, next turn | nothing (window state only) |
| `supersede` | a new claim replaces an old one; the old goes under `was:` | edit | `observe` |
| `summarize` | one claim `derivedFrom` many; the many are archived | `restore` | `observe` + `archive` |
| `archive` | leaves the board's state; kept in `.graphboard/archive/`, still citable by id | `restore` | `archive` |
| `forget` | the claim and its body are removed everywhere, including the ledger body and the archive | none | `forget` (the line keeps only its `body_hash`) |

- `forget` is what "off the record" and a request to delete need; the hash chain stays whole (section 2).
- A claim that cites an archived claim still resolves; one that cites a forgotten claim becomes a question ("this rested
  on something that was forgotten").
- Retention rules (`keeps.retention`) are the automatic form: `match` (type, age, stale, unused for, a flag) and `do`
  (one of the five). Rules run on a schedule or at board close, and say what they did in the ledger.

## 7. Interchange operations: adapters

The owner's "interchange operations" are `architecture.md`'s adapters, named for what they do between a source and a
board. One adapter is one source kind's:

| Direction | Operation | Today |
|---|---|---|
| in | `list`, `read`, `locate` (a locator with a fingerprint), `changed(since)` | folders and git repos (`sources.py`) |
| in | encode: source to claims in the board's vocabulary, each with its locator | pack encoders, `extract.py`, `python_map.py` |
| out | decode: board to a format (Turtle, JSON lines, Backstage files, a report) | `export`, `render`, pack decoders |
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

## 8. Backstage: one vocabulary and an export

Backstage's catalog format stays where it carries weight and stops being the schema of everything:

- **A vocabulary** (`backstage`, section 3), anchored to the core, for boards that map software. TOSCA and A2A agent
  cards are its neighbours, mapped to it only where a board uses both.
- **An encoder** that reads existing `catalog-info.yaml` files into a board, each claim citing its line.
- **A decoder** that writes `catalog-info.yaml` for Morphogen. `interface.md` already records this answer to Morphogen:
  "the Backstage files are an export from graphboard's own store, a small function that does not exist yet".
- **What Backstage cannot say lives in the core**, not in `spec.*` keys: a slot is a `role`, an option `fills` it,
  `lifecycle: candidate` is a claim about the option (a status), not a type. The export writes these back into
  Backstage's shape (`type: role`, `lifecycle: candidate`) for Morphogen until Morphogen reads something else.

## 9. Graphboard as it is, against this design

### What exists

| Piece | Exists as | CLI | MCP | HTTP | UI |
|---|---|---|---|---|---|
| Claims with evidence | items, evidence lines, `proof`, `link_fields`, `was:` | `edit`, `check` | `edit`, `remember` | `POST /c/<b>/act` | Items, item page |
| Stale claims | `sources.py` fingerprints | `watch` | (through `edit`) | | Items note, Sources |
| Decisions | `approval.py`, `.graphboard/log.jsonl`, undo | `review`, `undo` | (waits in queue) | `POST /c/<b>/review` | Review |
| A board's own ontology | `ontology:` in `board.yaml`; `rename`, `merge`, `retype` | `edit` | `edit` | | Types, item page |
| Standard terms | `term:` on types; Turtle export with prefixes | `export`, `query` | `query` | | Types ("Standard term") |
| Slots and options | `packs/design`, `compat.py` | `candidates`, `connections` | `candidates`, `connections` | | design section |
| Window, roughly | `recall.py`, `context`, the session and prompt hooks | `context` | `recall`, `context`, `overview` | | |
| Observers, processors | pack tools; `watch` for sources | `tools`, `run`, `watch` | `pack_tools`, `run_tool` | | Tools |
| Learned effects of actions | `experience` pack (`traces`, `learn`, `score`) | `run` | `run_tool` | | |
| A decision wire | `answers.py` | `answer` | `answer` | `POST /c/<b>/v1/systemone` | |
| Graph operations | `engine.py` (files, Postgres) | | | `POST /engine/<g>/v1/<op>` | |
| Hypotheses | memory pack `hypothesis`, `tests` | | `remember` | | |
| Sealing | `sealing.py` | | | | |
| SSSOM mappings | `packs/business/ontology/mappings.sssom.tsv` (carried, unused) | | | | |

### What is missing

| Piece | Missing | Where it goes |
|---|---|---|
| Ledger | observations are not recorded; no `cause`, `agent`, `activity`; no chain; no replay check | `approval.log` becomes `ledger.append`; `storage.py` gains it |
| Core anchors | `core.yaml` has two relations and no anchors; no `is:` on pack types | `core.yaml`, packs, `map_vocabulary` |
| Parameters | `speaks`, `agents`, `actions`, `keeps` do not exist; settings are spread over `client.yaml` keys | `client.yaml` (or its successor) |
| Mappings as claims | the SSSOM file is not read | a `mappings` module |
| Archive, forget, summarize, restore | only `undo` and `was:` | `board.py` operations |
| The `agent` pack | no card; `goal`, `action` and `rule` are spread over the memory and experience packs | `packs/agent` |
| Window | no budget, no pinned or salience, no per-agent window, no `see` record | `window.py` over `recall.py` |
| Actions | no action items that run; no `act`; no adapters that change a source | `actions` module, `board.act` |
| Cascode environment | a board cannot be observed and acted on as an environment | an MCP `observe`/`execute` pair, as `cascode/envs/mcp.py` reads |
| Agents and `allowed` | approval covers writes by mode, not by agent; nothing covers reads | `board.allowed` |
| Triggers and depth | `watch` is one step; observers of the board do not exist | `watch` grows `on:` |
| Interchange | folders and git only; no database, API or board-to-board adapter | adapters in packs |
| Backstage | no encoder, no decoder | `packs/software` |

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

### The content screen (`cms.html`)

A section appears only when the board uses what it shows, as module sections do today, so a plain knowledge graph board
looks as it does now.

- **Types** gains an "Is a" column (the core anchor) and a **Vocabularies** card: what the board speaks, how many items
  use each, and the unanchored words as questions.
- **History** (new, every board): the ledger as a timeline, filterable by agent and operation; each line opens what it
  changed; "what did we hold on date X" shows the board as replayed to that point; the chain's check result on top.
- **Window** (boards with the `agent` pack): per agent, what is in the window now, why (always, ranked, mounted), the budget used, and
  buttons to pin, unpin and evict. The rendered text below it, exactly as the agent sees it.
- **Agents** (boards with the `agent` pack): each participant, its role, what it may read and write, its trigger, its last writes.
- **Actions** (boards with actions): each action, whether its precondition holds now, its candidates, its risk, a Run
  button that goes through approval; past runs with predicted against observed effects.
- **Archive**: what left the board, when and by which rule, with Restore; forgotten claims show only as "forgotten on
  date by person".
- **Mappings** (boards with more than one vocabulary): the mapping claims, with their kind and evidence.
- **Settings** shows the six parameter sets, read only for agents, editable by the person.
- The **chat** beside the board becomes one participant's view: it shows that agent's window, so the person sees what
  the model sees.

## 10. What to build first, in order

Each step leaves the tests passing and is useful alone.

1. **The ledger.** Every `observe` and `decide` appends a line with `agent`, `activity` and `cause`; `undo` becomes a
   ledger operation; the replay check; the optional chain. CLI `ledger`, MCP `ledger`, the History section. This is
   `architecture.md` step 2 and everything else writes into it.
2. **Core anchors and `speaks`.** `core.yaml` with the six anchors and the shared relations; `is:` on the existing
   packs' types; `check` lists unanchored words and unused vocabularies. No item changes type.
3. **Archive, restore, summarize, forget.** With retention rules and the Archive section.
4. **The `agent` pack, first the window.** The pack card; `pinned`, `expires`, `salience`, `seen`; the budget and
   ranking over `recall.py`; mounted boards; the `see` ledger line; `window` on CLI, MCP and HTTP; the session hook uses it; the Window section.
5. **Actions and the environment wire.** Action items, `act` with approval by risk, predicted against observed, and the
   MCP `observe`/`execute` pair so a Cascode cascade can drive a board. The Actions section.
6. **Agents.** Participants, `allowed` per agent for reads and writes, triggers with a depth limit, per-agent windows,
   tasks with `takenBy`. The Agents section. Multi-agent boards work from here.
7. **Interchange and Backstage.** The `board:` locator, one database adapter (Postgres, read only), the Backstage
   vocabulary, encoder and export for Morphogen.
8. **Mappings as claims.** Read the business pack's SSSOM file, `exactMatch` across inference, a mappings board between
   two boards that share data.

## 11. Open questions for the owner

1. **Upper ontology:** map the six anchors to both BFO and gist (proposed), pick one, or keep them graphboard's own with
   no mapping until needed?
2. **The ledger's weight:** with state as the record, is the replay check worth keeping, or is the ledger only an audit
   log? And should `chain` be on by default, or only for boards that leave this machine?
3. **Forget:** is "the body is gone, the line and its hash stay" what forgetting should mean, or must the line go too
   (which breaks the chain)?
4. **The window's budget:** in tokens (needs a tokenizer per model) or in claims (simple, model-blind)?
5. **A working board's end:** archived whole with its ledger (proposed), or discarded after its summary is saved?
6. **Names:** the settings file (`client.yaml`), "interchange" or "adapter", "speaks", "keeps".
7. **Morphogen:** keep reading Backstage files that graphboard writes (proposed here), or move to a format of its own?

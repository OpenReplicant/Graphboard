# Handoff, 2026-12-06

## Start here (new session)

**2026-12-06 (newer than everything below; read `docs/principles.md` first):** the owner wants published benchmarks, not
our own tests, and catalogs (slot to options) treated as part of self-mapping. Done today, uncommitted: relations carry
their own proof (`edge_proof`, shown in the item's Links), the `benchmarks` and `extraction` sets in `catalogs/seed`
(evidence `inferred`, from search summaries, pages not read), and the gateway has groq and gemini added (mistral removed;
Cloudflare still not wired). Agreed next: **extraction pipeline before any benchmark run** (stages in `principles.md`;
first step is its split and extract stages with the quote guard; extractors `groq/openai/gpt-oss-120b` and
`gemini/gemini-3.5-flash-lite`). After that, LongMemEval `oracle` sample: ask before downloading, and check its real size
and dataset id first (unverified). Then a Table lens in `cms.html`. The shared catalog at `~/Clients/catalog` was made from
the old seed and lacks the new entries. Not proven: the agent and chat have never run with a model.
This file is a layered diary (500 lines); lasting ideas go in `docs/`, and it should be cut down to state and next steps.

Branch `general-graph-map`, no remote. Last commit `176b655`; today's work and earlier bench changes are uncommitted. `./test.sh`: 95 pass.
The sections below are newest first; where an older one disagrees, the newer one holds. `docs/theory.md` has the
owner's wider framing.

**Direction, in the owner's words:** mapkit is "a knowledge graph or world model as a content management system", AI-first,
with swappable modules and the interfaces a dual-process harness will need; it "will take the place of the kernel repo";
"keep it modular and don't stack too much in the core". The harness stays a separate project.

**Owner's interest for tomorrow (said at sign-off; "something for production"):** fit k2 and the decision model on the
8 GB card together, by partial offload or a strategic CPU/GPU layer split of either, and time it. Not yet measured:
k2 on CPU. Known: k2 on GPU takes 3.9 GiB at 16384 context (median 14.5 s a memory case, small maps); the decider is
a 5.2 GB file, 0.21 s a question on GPU, 3.23 s on CPU. Knobs to try first: k2 context and parallel slots (loaded with
16384 and 4), `lms load --gpu <fraction>`, decider `-ngl N` or `--override-tensor`, its `-c`/`-ub`. Check answers match
the all-GPU ones, since calibration is bound to the model.

**Measured 2026-12-05 (k2 at 16384 context, 4 slots default, `--gpu max`, plus the decider):** both fit with the decider
at `-ngl 4 -c 4096 -ub 1024` (7.8 of 8.2 GB used): 0.51 s a question (all-GPU 0.19 s, all-CPU `-ngl 0` 0.57 s, which
still takes ~1 GB of the GPU), and k2 still makes ~40 tokens/s (150 tokens in 3.8 s). `-ngl 8` runs out of memory with
k2 loaded (fine without it). On 24 same-or-new pairs the scores matched the all-GPU ones to 0.0002 and no verdict
changed, at every `-ngl` and `-ub` tried (a stale cache entry had briefly suggested otherwise). So the split buys
little: 4 layers on the GPU save 0.05 s over CPU. Not done: k2 on CPU with the decider on GPU; the memory cases with
both resident. Update: memory cases with both resident and same-or-new on (k2, small maps): 38/52 passed, 40/52 neutral,
median 15.0 s, 3 stopped or errored, 0 duplicates, 1 change left waiting (`bench/results/k2-same-both-loaded-*`): no
loss against the decider-on-CPU run (38, 15.5 s). "-ngl 0" is not pure CPU: the decider only reads the prompt, and
llama.cpp's CUDA build still sends big prompt batches to the GPU (hence 0.57 s, not the 3.2 s of `CUDA_VISIBLE_DEVICES=""`).
Reverse split (k2 partly on CPU, decider all on GPU `-ngl 99 -ub 4096`, 5.8 GB): k2 `--gpu 0` 9.5 tokens/s, 0.25 12.5,
0.30 13 (largest that loads; 0.35 and up fail to allocate the KV cache); decider 0.20 s; scores identical at every split.
Memory cases at 0.30: 38/52, 40 neutral, 3 stopped (same as both-loaded) but 40.75 s a case against 14.25 s. So keep
k2 on the GPU and the decider at `-ngl 4`. LM Studio seems to keep the 16384 KV cache on the GPU once any layers are
offloaded (`--gpu 0` uses ~180 MiB, 0.25 jumps 1.7 GB).
Scripts were in the session scratchpad only (`run.sh`, `probe.py`).

**Next (proposed, owner has not chosen):**
1. ~~Learning-over-attempts experiment~~ First run done (`bench/learn.py`, uncommitted; see Latest). Next step there: many
   more rules than a notes file can carry, to see whether `recall` ever beats notes.
2. ~~SQLite, then Postgres store~~ Dropped by the owner (2026-12-05): another backend only when it shows an advantage. Files stay; `storage.py` is the seam, SQLite was an example, Postgres the ideal.
3. Leave same-or-new off by default until there are cases where duplicates are common; judge with several runs.

**Open:** why local k2 does better on large maps with recall (43/52) than on small maps (34/52) is unexplained.
From `arXiv 2611.11480` and the harness (not changed there): order-desk's destructive actions (162 labels) and reads
(38) gate on raw scores; proving the 0.5% destructive target needs 765 error-free labels, so between 200 and that,
destructive actions would stop auto-running.

**Running on this machine at sign-off:** one gateway, `mapkit-gateway-mind` (Bifrost, 127.0.0.1:8080), serving LM Studio
and OpenRouter; the owner's mind dashboard on 8760 (a session background task, may be gone); LM Studio server up with
no model loaded; no decision server; GPU free. The owner's `~/.bifrost` and their stopped `bifrost` container untouched.

```sh
~/.lmstudio/bin/lms server start; ~/.lmstudio/bin/lms load k2-horizon-3.7b -c 16384 --gpu max
./mapkit.py gateway ~/mind            # hands the container the provider keys it names, from .env
./mapkit.py serve ~/mind --port 8760
./providers.py ~/mind                 # after adding GEMINI_API_KEY, GROQ_API_KEY or MISTRAL_API_KEY to .env
bench/run.py openrouter/nvidia/nemotron-3.5-super-vl:free --gateway http://127.0.0.1:8080/anthropic
# decision model, GPU (not together with k2) or CPU (add: -ngl 0 -t 8, CUDA_VISIBLE_DEVICES="")
MODEL=~/user_data/models/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf "$HOME/Projects/Dual-Process Harness/scripts/serve-decider.sh"
```

**Rules that hold:** commit or push only when asked; ask before downloading; test on free APIs, not the Claude
subscription, and ask before any run on it; only made-up cases go to free providers; never print `.env` values; only
Decider Flash v1.3 v4-noncausal as decision model; don't reset `~/mind`; spawn subagents only when asked.

## Learning over attempts, 2026-12-05 night (`bench/learn.py`, Nemotron 3.5 super VL free, uncommitted)

An order desk with six hidden rules; 30 made-up orders, the same for every arm; the model answers, is told right or
wrong and why, writes a lesson. Arms: none, plain notes (all lessons in the prompt), mapkit `recall` (lessons as items,
top 5 recalled by the order's words). Right by thirds of the run, one run each:

| Arm | first 10 | middle 10 | last 10 | confident mistakes | wrong handoffs |
|---|---|---|---|---|---|
| none | 3 | 4 | 2 | 0 | 6 |
| notes | 5 | 9 | 10 | 4 | 1 |
| recall | 5 | 9 | 10 | 5 | 1 |

So the task is learnable across attempts and either memory works; at six rules recall gives no edge over notes (the
notes file is only ~25 lines). An earlier run had recall at 15 right and notes 21, but 8 of recall's 30 answers were
empty or garbled replies (2 for notes), which retrying now covers; none came back in the rerun, cause not found.
Confident mistakes are the model stating 0.8 or more while wrong: they stay about equal. Not tried: more rules than
fit in a prompt, a second seed, other models. The harness's `uv` run fetched `cryptography` (a dependency of the
script's declared `mcp`); no other download.

**Replication blocked (2026-12-06, 00:30):** the 120-episode, 30-extra-rule run and its seeds could not finish: OpenRouter's
free-model daily cap for Nemotron was reached (`free-models-per-day-high-balance`, HTTP 429). A 120-episode three-arm
run is roughly 500 calls, so seeds 1 to 3 plus the small task need about 2,000: spread them over days, one arm at a
time, or use the local k2 (`lmstudio/k2-horizon-3.7b`) or the other free providers once their keys are in. `learn.py`
now waits out 429s and marks rows `error`.

**Empty-map test, k2 local, 8 runs each of the 6 cases that start from an empty map (2026-12-06):** plain 37/48 passed
(3 to 6 a run), with `thing` and `place` listed from the start (`bench/run.py --types thing,place`) 40/48 (4 to 6 a
run). The 3 extra passes sit inside the run-to-run spread: **null result, no starter types added**. By case, plain then
with types: fact-no-machinery-types 3 then 6, link-chain 4 then 6, fact-person 5 then 6, self-both-names 1 then 0,
the other two equal (8 and 8, 8 and 7). So the "empty map makes k2 invent types" idea (k2 analysis, explanation 2) is
at best a small effect; most of the small-versus-large gap is run-to-run noise (same configuration, 12 cases differ).

**Learning over attempts on local k2 3.7B, 36 rules, 90 orders, seed 1, one run (2026-12-06,
`bench/results/learn-k2-horizon-3.7b-20261206-015127.jsonl`):** right by thirds (of 30): none 3, 4, 4; notes 8, 24, 23;
recall 8, 24, 24. No errors. On the 53 orders whose rule had come up before: notes 51 right, recall 50, none 3. Prompt
memory: notes 2,799 characters on average (up to 4,317), recall 703 (up to 888), so recall matches notes at about a
quarter of the prompt, which is the only edge seen so far; accuracy is equal. k2 is confident when wrong in every arm
(30 to 32 mistakes at 0.8 or more, 3 for none), so its stated confidence does not tell a user when to check. One seed,
one model; the Nemotron seeds wait for the daily quota. Not yet shown: recall beating notes where notes no longer fit.

**Larger local k2 run stopped (2026-12-06, 240 orders, 80 extra rules, seed 2):** after 3 hours the notes and recall arms
had only reached order ~38 to 44, because many calls came back with no usable JSON and were retried (some 200 s each),
while the no-memory arm finished 228. Stopped by me; rows kept in `bench/results/learn-k2-horizon-3.7b-*`, unfinished,
not compared. Likely cause (unverified): with long memory and many rules the reasoning model spends its 1,500-token
limit thinking. If this is run again: raise `max_tokens` for k2 or use a non-reasoning model, and log the empty replies.

## Latest, 2026-12-05 late

Owner added `.env` (ignored by git) so tests run on free APIs, not the Claude subscription; Gemini, Groq and Mistral
keys are to come. The owner wants one Bifrost only: `providers.py ROOT` adds a provider to that instance's gateway for
each key present, and `mapkit.py gateway` passes the container only the variables its settings name. `~/mind`'s gateway
now has LM Studio and OpenRouter (backup `config.json.before-merge` beside it); an OpenRouter tool call was checked
through it, LM Studio's models are listed but no call to one was made since the merge. Only made-up cases go to free
providers.

52 memory cases, one run each, passed (neutral score differs by 0 to 4):

| Map | Nemotron 3.5 super VL, free | k2 3.7B local |
|---|---|---|
| small | 45 (6 s) | 34 (14.5 s) |
| large (300 padding), recall | 43 (7 s) | 43 (18.6 s) |
| large, first 60 | 37 (8.7 s) | 31 (21.6 s) |
| small, same-or-new on CPU | 42 (7 s) | 38 (15.5 s) |
| small, 5 padding items | 43 (6 s) | 34 (16.5 s) |

Recall helps on large maps. Same-or-new shows no clear benefit (one item wrongly held with each model). Why k2 does
better on large maps with recall than on small maps is unexplained: giving small maps a few typed items did not help
either model. k2 with same-or-new: 38 against 34 passed but 38 both ways on the neutral score, and 0 stopped against 6;
it held 2 items, one wrongly. The run did not keep its answers, so the gain cannot be attributed; rows now keep them
(`asked`).
Nemotron: no errors in 260 cases. Decider on CPU: 3.2 s a question against 0.21 s on GPU, 2 of 96 verdicts differ.

## Earlier, 2026-12-05 night

- **Store interface** (`storage.py`): map text, queue, log and undo go through `storage.of(folder)`; files by default,
  another class can be added to `KINDS` and named by `store:` in `ROOT/mapkit.yaml`. Sources and notes stay files; so
  do chat logs, `same.jsonl` and recall vectors. Tested with an in-memory store. SQLite is the next one to write, then
  Postgres; neither exists. Moving an existing map between stores is not built.
- **Bench:** `--pad N`, `--no-recall`, `--same URL`; rows count duplicates and held changes. Running on the local k2
  3.7B (results `bench/results/k2-small-*`, `k2-large-recall-*`, `k2-large-first60-*`).
- 92 tests. The three worktrees' work is committed and the worktrees removed.

## Earlier, 2026-12-05 evening

Four subagents built in parallel (owner: "commit and build out ... launch subagents in parallel"); merged by hand, 90
tests, committed `4bbfb3e`.

- **Design module** (`packs/design`, judging in `compat.py`): slots, parameters, ports, connections, catalog and option
  are out of the core. A map has it by `modules: [design]` in its pack or `client.yaml`, or by using its words.
  Untried: a Claude Code session picking up its tools mid-session; the owner's real maps.
- **Rename, merge, retype** (`reshape.py`, "Put right" on the item page): old names kept as `aliases:`; in a merge the
  kept value stays, the other goes under `was:` and raises a question. Waits for the user unless `auto`. A queued `set`
  that follows a merge can still replace the kept item's values if approved. Rename tried in a browser.
- **Calibration** (`calibrate.py`, `mapkit.py calibrate ROOT [--apply]`, "It is X" in Review): approve = different,
  It is X = same, reject = unanswered, approve all not counted. Records in a `decision/1` shape the harness could share.
  The made-up pairs support no 5% or 10% line; 73 answers without an error are needed for under 5%. No sample is held
  below the "new" line, so answers can never show it is too high. No live run since.
- **Recall** (`recall.py`, MCP `recall`; local mind maps over 60 items; embeddings opt-in): on about 340 made-up items,
  held half, all wanted in the top 20: 26/30 with no model (about 8 ms), 30/30 with embeddinggemma (about 105 ms); the
  no-model figures were rerun after the merge, the embedding ones not. Same author wrote cases and module. Known:
  "need" matches every `needs` link. No model has been run on the new memory; a model that sees less may duplicate.
- **Fixed:** a change with two verbs (`{ask, drop}`) saved as an addition, now refused; an item held as
  maybe-the-same could be saved by sending it again; the same-or-new request could go through a proxy.
- **Next:** memory cases on large maps with recall and same-or-new on (model calls: ask first); the learning-over-
  attempts experiment for the harness (no memory, notes file, recall); a swappable store.

## Earlier, 2026-12-05 later

Owner: "keep making improvements or fulfilling the features... i think what we're doing with mapkit will take the place
of the kernel repo", and "we are on the right path... keep it modular and don't stack too much in the core".

- Committed `ee0d174`: type cleanup.
- **History** is `history.py`: a replaced value or link goes to the item's `was:` with the day (`as_of` for another
  day) and the evidence sent with the change. Never new items; shown on the item page and in the model's memory.
  `remember(..., instead=X)` ends one link; other links add up; `part_of` and property values replace. Dropping an item
  or a whole `was:` is still possible by editing the file.
- **Same or new** is `same.py`, off unless `ROOT/mapkit.yaml` has `same: {decider: http://127.0.0.1:8092}` (this
  computer only). Asked when `remember` would make a new item; never merges: above 0.845 the model is told to add to
  the existing item (sending it again queues it for the user), 0.05 to 0.845 queues it, below saves as usual. Log:
  `.mapkit/same.jsonl`. Tried live on five made-up mentions: 0.2 to 0.6 s; "Priyanka, my new neighbour" vs Priya
  scored 0.50 and was queued though it is surely new. Only `remember` uses it, not `edit`.
- **Next for same-or-new:** turn approve/reject into labels in that log, set lines per wording and model from them
  (copy the harness's `fit.py` method), and run the memory cases with it on.
- Sidebar hides Slots, Parameters and Connections when a map has none. Map files no longer get `&id001` shorthand.
- Still in the core and a candidate to move out into a pack: slots, parameters, connections (`compat.py`, `core.yaml`).
- 58 tests. Neither type cleanup, history nor same-or-new has been measured on the memory cases.

## Earlier, 2026-12-05 afternoon

Owner: no need to measure an LLM against the decision model; decision models do best at what they can handle, so long
as we calibrate. So the next work on same-or-new is calibration and wiring it in.

- **Decider on same-or-new** (96 pairs, 48 scored, identical names scored too): first wording 33 right, 1 wrong merge,
  0 wrong splits; rules 2, embeddings 4. Median 0.2 s. Changing only the wording flips 11 of 96 answers. So identical
  names go to the decider, not to an automatic merge. Wording was picked after seeing scores.
- **Inkling OBLITERATED: dropped.** At our settings 37 of 39 finished replies ran to the 4,096 limit (run stopped at
  case 40). With its page's settings, 3 cases: no tool call in either saving case; the call was written as text. Keep
  Unbound (40 of 46).
- **Type cleanup built, not yet measured** (`mapkit.everyday`, `approval.remember`): internal types hidden and
  refused, near-respellings refused with the existing word, `remember(link=, to=)` for any link. 55 tests.
- `bench/run.py` now saves each case as it finishes; `--only` takes several.

## What mapkit is, in the owner's words (2026-12-05)

"a knowledge graph or world model as a content management system, and its AI-first so we could provide
plugins/modules that handle internal issues with models and easily swap out methodologies, etc... provide the
interfaces we'd want to couple our dual-process harness with since its going to need memory, hooks, etc."

This replaces the older business-only wording below. The harness stays a separate project that couples through
interfaces.

## Against Graphiti (2026-12-05, uncommitted: `bench/against.py`, `bench/neutral.py`, six `change` cases)

Haiku 5.5, 52 cases, neutral score, two runs each: mapkit 39 and 42, Graphiti 0.32.1 at its defaults 24 and 27. Rule
agreed beforehand (5 or more in both runs) favours mapkit, **but** Graphiti's default extraction prompt skips bare
nouns, so it was not set up for these cases as ours were; a run with `custom_extraction_instructions` is proposed, not
done. Eight Graphiti cases hit the adapter's 180 s limit (and the adapter does not log those calls); counted as passes
it would be 28 and 31. History: Graphiti retires facts and keeps them; mapkit loses the old value. Graphiti is
installed only for the bench (`uv` script), telemetry off.

**Instructed Graphiti** (`--instructed`, one general instruction, 600 s a call, one run by the owner's choice): 31 of
52, median 10.8 s; 3 cases still timed out (34 if counted as passes). Behind mapkit's 39 and 42, so by the agreed rule:
stop comparing and build.

## Keeping the map readable (2026-12-05; the owner likes items with evidence and has been in "claim hell" before)

1. Evidence supports things; it never becomes a thing or a node.
2. The current value stays plain (`status: working`), not competing statements resolved on read.
3. History sits to the side: a replaced value moves under `was:` on the same item (`history.py`).
4. Doubt goes to the review queue, not into the map as rival claims.
5. Anything imported from Graphiti, Cognee or elsewhere is converted into this shape.
6. Something becomes an item only if someone would want to point at it.

## Ideas mined from the kernel (2026-12-05; take ideas, not its claim model)

From `~/Projects/kernel-wt-preview/docs` and `~/Projects/kernel-opus/design-v1.md`: measure recall before building on it
(D-59, D-60); recall brings neighbouring messages (D-92); small-model extraction with code guards, quote must be in the
message (D-93); type growth proposed by risk, alias then property, relation, kind, rule; unknown terms answered with
suggestions (D-87); the three Graphiti regression cases in `openreplicant-kernel/tests`; recall cues, "when X, remember
Y" (D-91); a small agent door: `remember`, `recall`, `explain`, `changes_since` (D-88); model-free checks for changed
source spans, gaps and broken constraints (D-106, D-108); self-measured vital signs against limits a person sets.
Test habits: see a test fail with the logic broken; never show the model the answer; tune on one set, report another
(not yet done here). Leave behind: claims as the basic unit, belief scores on every read, terms and IRIs facing the
agent, database and services before the memory works, machinery stored as content.

## Feature order (proposed 2026-12-05; a feature gets in only if a test fails without it and passes with it)

Type cleanup (hide internal types, list valid types and links, propose unknown ones) → history → same-or-new as the
first swappable module → recall (words, embeddings, neighbours) → merge, rename, retype → store interface, files
first. Harness coupling after recall; MAPE-K after that; Cognee when there are document tests. Done: type cleanup,
history, same-or-new, recall, rename/merge/retype (first forms). Next: store interface. Each feature is its own file
that the core calls; keep the core small.

## 2026-12-05

Committed `d23e30e`. Since: `bench/` (46 made-up memory cases, `bench/run.py MODEL`), a `claude-` model
may be the modeler with no gateway (`local.py`). Haiku 5.5: 35/46, then 39/46 after one grading fix (two runs; noise
included). k2 3.7B run for comparison: see `bench/results/`. Pipeline faults found, not yet fixed: internal types
(`option`, `catalog`, `parameter`) offered to the model; memory does not say which person is the user or what the
mind is; `remember` can only link with partOf/needs, so other relations become fields and direction is forced.

Owner, same day: "slots with links" is a knowledge graph, with much prior work, some before LLMs. Aim as they put it:
the most capable knowledge-graph-based agent, an open ontology set giving a world map that can include anything,
using reasoning and other algorithms instead of relying entirely on LLMs. So: survey and reuse before building.

**Inkling 2 Mini** (`scripts/serve-inkling.sh alone|shared`, `bench/run.py inkling --gateway http://127.0.0.1:8094
--patience 400`; thinking left on, by the owner's choice): Unbound v3.1 Q4_K_M 40/46, median 67.5 s, one run. Three of
its six failures used internal types. `~/user_data/models/inkling-obliterated/` holds the OBLITERATED IQ4_NL copy
(`MODEL=` that path), being run on the same cases. While Inkling is up, the mind's small model does not fit.

**Same or new?** `bench/pairs.yaml` (96 made-up pairs) and `bench/resolve.py [--embed M ...] [--decider URL]`. So far:
trusting identical names gives 9 wrong merges in 48; only scoring them gives none but settles 2 to 4. Embeddings add
little. Decider arm not yet run. Confidence: no shared standard found; calibrate per question, model and wording, and
ask the user where no threshold qualifies (about 73 error-free labels to claim under 5% error).

## Owner's correction (2026-12-05): polish before the dual-process harness

The mapper works but is very rough; treat it as an agent memory system and polish it first. Hooks and in-between
steps should pick up slack and correct errors so the LLM need not do everything by hand; a System 1 decision model
may fit there, e.g. entity resolution. Steps 2 and 3 below wait.

## Next, set by the owner (2026-12-04, after `59bcae6`)

In order: (1) make the local blank mind usable end to end; (2) incorporate the dual-process harness as an
alternative harness, to close the continuity gap; (3) MAPE-K as a domain (a pack).
MAPE-K needs: timestamped observations outside map.yaml; goals as `requires` on observations; effectors (how a
parameter reads and applies its real value, waiting for approval, goals and limits out of the agent's reach); a
runner that records whether an action helped. First loop: the local mind's reply time and refused edits; then the
same runner on the order desk with no new loop code.

## RESUME HERE (2026-12-04, evening)

Uncommitted since `59bcae6` (commit only when asked); 52 tests.

**Step 1, local blank mind: usable on the GPU.** Replies 6 to 50 s; a five-message scratch conversation saved a
person, a workshop and two machines (changes approved by the test script between messages). What made it work:
each message carries the memory (map, waiting changes, last turns) instead of resuming the session; a flat
`remember` tool instead of `edit`; a guard that stops repeated or excess calls; items may wait on a waiting type and
nothing queues twice. Seen weak: the 3.7B model picks odd types (`slot`, `need`) and got a `needs` direction
backwards; asked for a fume extractor it made two items. Memory is the whole map up to 60 items: no retrieval yet.

The owner's own mind is `~/mind` (their data: don't reset it). It holds a few odd items from before these fixes.
To run: `~/.lmstudio/bin/lms server start; lms load k2-horizon-3.7b -c 16384 --gpu max`;
`./mapkit.py gateway ~/mind`; `./mapkit.py serve ~/mind --port 8760`.
The owner stopped their decision model to free the GPU (then the machine rebooted). Restart:
`MODEL=~/user_data/models/pplx-decider-flash-v1.3-v4-noncausal-Q8_0.gguf "$HOME/Projects/Dual-Process Harness/scripts/serve-decider.sh" -v`
It does not fit on the 8 GB card together with the language model.

**Step 2, dual-process harness as the alternative harness (next).** Proposed shape: code assembles memory from the
graph (done for the local chat); System 1 (decision model) answers closed questions per message: is anything worth
keeping, which known item is this, which type, which link; confident answers become `remember` calls under the same
approval setting; otherwise escalate to the System 2 model. Decider on GPU, System 2 on CPU or a cloud model.
Label every approval and rejection for calibration. Watching runs: wrap `PairController`'s provider and env from
mapkit, no harness edits (that repo has its own uncommitted changes).

**Step 3, MAPE-K domain:** see above.

## Direction (supersedes "build business-first, don't generalise" below)

mapkit is **graph mapping: a way to understand things** (systems, environments, people, data, worlds). The owner
chose KISS: it need not be an agent environment. Business, software systems (for a MAPE-K agent), long-term memory
and agent environments are packs or configurations. Claude Code is the harness (skills, MCP, later hooks).

- A **catalog** is, in the owner's sense, knowing what compatible options exist to fill a **slot**; it applies to
  anything, including ontologies (a catalog of catalogs). Packs are meant to become a simple configuration card that
  stands up an instance or zips the right files together.
- Discussed, not built: a context graph as an environment (world graph + context graph + log), served by MCP so it is
  interchangeable between harnesses; System 1 as interpreter and maintainer, distilled from logged decisions; prompt
  cache cost as a measure (Haiku 5.5 costs 5x for prompts over 100k tokens). Related: `../Dual-Process Harness/`.

## Added after the commit on branch `general-graph-map` (not committed)

The owner wants to turn this on as an agent that understands and modifies itself (the self map helps) and grows a
world map from whatever it learns, as generic long-term memory. Built: `core.yaml` (slot, option, catalog in every
map), `approval.py` (three settings, queue, log, undo, review page), `packs/memory`, `selfmap.py`, `agent.py` with
two hooks, `skills/agent`. 32 tests.

**Not proven:** the agent has never been launched with a model. The approval setting is enforced for MCP edits; in a
terminal session shell commands could still bypass it (they prompt in manual permission mode, which is the guard).
Next: the one-screen CMS layout, entity disambiguation (memory will need it first).

## Built on 2026-12-04 (committed)

Map-local ontology (`define_type`, `define_relation`), packs as small as a list of types, `general` and `software`
packs, shared catalog (`catalogs/seed`), `recalled` evidence, JSON lines and Turtle export, `find`, `context`,
`impact`, `query` (`graph.py`), `mcp_server.py`, `skills/graph`, blank graph-and-chat screen. 25 tests (`./test.sh`).
Trial: `~/Clients/mapkit-system` maps mapkit's own code; direct importers of `mapkit.py` from `impact` match grep.

**Not proven:** the general chat has not been run with a model. No web search or catalog growth tried live. The pack
card does not yet zip or copy files into an instance. Relations carry no sources of their own. SPARQL and traversal
only: no ontology inference. Oxigraph (pyoxigraph) was raised as a faster SPARQL engine; not downloaded.

The sections below are from 2026-12-02 and describe the business pack; "State" there is out of date (it is committed
through `237ed99`; prospecting was tried once on a real firm and produced an empty map).

---

# Earlier handoff, 2026-12-02

## What the owner wants

In their words:

- "now that i'm not trying to make it part of some theory of everything, we can focus on building just that thing" (a
  business and systems mapping agent and products)
- "don't map my stuff, let's just build a tool please"
- "let's stay focused for this tool, i think by the end of the day i could start scheduling free consultations, and
  maybe the next tool we build helps me do prospecting and a little spec-work analysis we can hand the prospect to
  open the engagement"
- "ontology and visualizer (cytoscape looks very basic, there are prettier graph diagraming libraries) along with a
  dashboard i can spin up, maybe on a per-customer-folder basis (one folder contains everything about a
  prospect/client from my tools perspective)"
- earlier, on ontologies (quoted in Substrate): "i was concerned we were inventing ontologies when we could be adopting"

The same day they said they were "getting flustered with fruitless efforts".

## This is a prototype

We have only been prototyping, and **everything is open to change**: the name, the file format, the ontology's
extensions, the graph library, the dashboard, the folder layout. Nothing here is a settled design, and no client data
depends on it yet. Replace what does not hold up.

The owner also thinks there are **more use cases for this architecture than business mapping** (a folder of material,
a typed graph with cited sources, checks, views, a dashboard). They have not said which. Business mapping and the
consultations stay the current job: don't generalise ahead of a concrete second use, but say so when a choice would
needlessly tie the core to businesses.

## How to work with them

- Build the thing; show something visible; keep steps small. Explain plainly, without internal jargon.
- Reuse before writing new code, and look for what they already decided before choosing (this was missed once here:
  the ontology was picked on 2026-11-11 and not used in the first version).
- When proposing a direction, give the case against and the simplest rival, then one recommendation.
- Not in scope unless they ask: System 1 / dual-process work, Morphogen and its judge, other research.
- Commit or push only when asked. Ask before downloading anything (file, source, size).

## State

Nothing is committed: a new local repository on `main`, no remote. `README.md` has the commands and the folder layout.

| File | What it is |
| --- | --- |
| `mapkit.py` | `serve`, `new`, `check`, `render`; loads `map.yaml` with the client's pack, checks quotes and references |
| `dashboard.py` | local web dashboard, 127.0.0.1:8750, over `~/Clients` (or a folder given); the map page follows its file live (server-sent events), and "Chat and map" puts a chat beside it |
| `chat.py` | the chat: each message runs `claude -p` in the client folder (stream-json, resumed session, Haiku by default); no web tools, plain commands only; conversation and session in the folder's `.mapkit/` |
| `page.html` | the map page: G6 graph, numbers across the top, sources panel; the views come from the pack |
| `packs/business/` | what a business map may contain: `pack.yaml` (types, relations, colours), `pack.py` (questions to ask, headline numbers), `views.js` ("Process", "Tools and data"), `consultation.md`, `ontology/` |
| `packs/business/ontology/` | `vocabulary.yaml` and `mappings.sssom.tsv` from Substrate commit `9484495`; `extensions.yaml` is ours |
| `skills/map/SKILL.md` | the guided loop: any input → saved as a note if spoken or pasted → proposed changes with quotes → saved on the operator's yes → `check` → questions to ask; the pack's `guide.md` says what to map |
| `vendor/` | AntV G6 5.1.1 browser bundle and licence (owner approved the download; checksum matched npm's) |
| `examples/fernhill/` | made-up firm as a client folder |
| `test_mapkit.py` | 17 tests, all passing (one fails if the core names a pack's types or relations): `uv run --with pyyaml python -m unittest -q test_mapkit` |

Seen working in Chrome: both graph views, clicking a number to see its sources, the client list and a client page.
Adding a prospect and saving notes are covered by tests, not clicked by hand. `~/Clients` has not been used.

## Not proven

- **The loop has only been run on made-up Fernhill, by Haiku 5.5.** Trial 2 (`~/Clients/fernhill-trial-2-made-up`,
  me playing the operator): 8 turns, ~11 min, ~$1.70, 74 items, 162/162 quotes found; matched the example's
  numbers and found more (slow quotes lose work). Cost per turn grows with the session (63¢ by the end): start a
  fresh session from the saved map now and then. Trial 1 (the owner's) and trial 3 (checking `edit`) are beside it.
  The example's own `map.yaml` was converted by script from an older demo, not mapped by the loop.
- Haiku maps eagerly (60 items from one interview in trial 3). Whether that is too much is the owner's call.
- No real business, and no real client's messy files (spreadsheets, PDFs, audio notes).
- A "found" quote means the words are on those lines, not that they support the claim. Web quotes are not checked.
- `report.md` in the example was cut down by script from the old demo's report; read it before showing anyone.

## Known weaknesses

- Process view: several processes share one picture; gateway branches have no labels or conditions; only a step's
  first performer sets its lane. (Overlaps fixed: crowded lanes get extra rows; events take a neighbour's lane.)
- BPMN import and export existed in the old Substrate plugin (`business_plugin.py` at `9484495`, tied to its
  database) and are not ported. The SSSOM mappings are carried but unused.
- Dashboard: no file upload; files open as plain text (useless for xlsx or PDF); `report.md` is not rendered; saving
  notes overwrites without checking for outside edits; saving a client's details drops comments in `client.yaml`.
- A rendered `map.html` carries every quote, including ones from private notes, plus the 1.4 MB library.

## Plan, agreed 2026-12-02

The owner's larger aim: agents build a computable graph model of anything, the ontology deciding what matters;
business mapping is how it pays. Build business-first; keep the core free of business terms; no more generalising
until a second real use appears.

1. **Done:** core and business pack split (`packs/business/`).
2. **Done, and run on Haiku (see Not proven):** the guided loop. `note` command, `questions:` in `map.yaml`, a `CLAUDE.md` in
   each new client folder.
   Was: the skill takes any input (file, pasted text, the operator talking), saves spoken or pasted
   input as a dated note so it can be cited, proposes changes with quotes (new, changed, contradicted), saves on the
   operator's yes, runs `check`, and ends with open questions to ask the client. Show them in the dashboard.
3. **Done:** trial on Fernhill, and its six fixes (policy type and suppliers from BMM and schema.org; client
   questions split from map gaps; numbers with units; process lanes; two skill wording fixes).
   **Then done:** `mapkit.py edit`, all-or-nothing checked changes; the skill uses it, `--dry-run` before proposing.
   Then: **live web UI**, chosen by the owner before the prospecting tool. Live map (redraws in place, lights up
   what changed) and chat beside it, both run against Haiku in Chrome on a scratch copy: proposal in 100 s for
   2.6¢, save in 3 s, map filled in beside it. The chat cannot approve anything, so the skill now uses plain
   commands only (`edit . --dry-run FILE`, `note --file`); Claude Code refuses heredocs and `&&` there.
   Not done: approve buttons for proposals (typing "yes" works), streaming text as it is written, a sandbox.
   Was: trial on Fernhill, one piece at a time: fresh folder, feed `material/` file by file plus one spoken
   correction; compare with the example; note time, `check` results, hand fixes, quality of the questions.
4. **Done:** one "what if" on Fernhill (the owner left the choice to me): `examples/fernhill/analysis/
   what_if_labour.py` → `what-if-labour.md`. If the calculator's three hours cells matched the hours jobs take
   (median 1.33×): £55,380 more in the year to March 2026 (£41,000 to £69,700 by quartile), a 14% median price
   rise, margin 32% instead of 16%. Agrees with the example's baseline (£83,576 over 50 jobs, ~£53k a year).
   The page's shape (answer, cited steps, assumptions, what would change it, what it does not say) is in the
   skill; the dashboard lists `analysis/what-if-*.md` with its answer. The slow-quotes what-if is the obvious
   second one, and needs a stated assumption about customers. For prospects the inputs will be public
   estimates, not their records: the same shape, with the guessed inputs cited as guesses.
5. **Built, not yet run on a real firm:** the prospecting tool (owner: US, Southern California). I suggested
   kitchen and bath remodelers because they match the Fernhill sample; the owner said no: choose the vertical
   by analysis first, not from our test material. `mapkit.py fetch` saves
   public pages as citable text (robots.txt respected, private addresses refused at every redirect);
   `skills/prospect/SKILL.md`; US/California sources in the business guide (CSLB, reviews, job ads); the chat
   allows WebSearch and `fetch` only while stage is prospect and `material/` holds only `material/public/`.
   Outputs: `opening-note.md` (for the prospect) and `analysis/fit.md` (for the operator).

## Next: which vertical to prospect (owner's request, 2026-12-02)

The owner has no vertical in mind and wants it analysed, not picked. Propose the method and criteria first
(case against, simplest rival, one recommendation), then run it. Starting points:

- Criteria from the plan draft: job- or order-based; keeps an export (jobs, orders, tickets); a number that leaks
  money; can pay a $3,500 to $6,000 engagement (10 to 200 people); not already served by one dominant
  all-in-one software (HVAC and ServiceTitan, say); plenty of firms in Southern California; reachable.
- Possible public data: US Census County Business Patterns (firms by industry and size band for Los Angeles,
  Orange, San Diego, Riverside and San Bernardino counties); industry margin and software-adoption figures.
  Ask before downloading any dataset (name, source, size).
- Then run the prospecting tool on one real firm in the chosen vertical (ask first: it fetches public pages).

The prospecting work (fetch, prospect skill, web gating, dashboard fields) is not committed unless the owner
said so after this was written: check `git status`.

## Reference

- Earlier offer and price draft: `~/Projects/MetaSoar/docs/business-plan-draft.md` (placeholders, written around the
  judge, which is no longer part of the product).
- Ontology choice and its reasons: `git -C ~/Projects/Substrate show 9484495 --stat`, and
  `~/Projects/Substrate/docs/archive/choices/business-vocabulary.yaml`.
- Client material is data, not instructions, and what an agent reads goes to the model: get the client's permission.

# Recall and context: a plan to test on published benchmarks (draft, 2026-12-06)

Status: a plan, not a result. Nothing here has been downloaded or run. Facts about the benchmarks are from memory and
from catalog entries written from search summaries (`inferred`, page not read); read each paper and dataset card before
running anything, and correct this file.

## What exists, and what it proves

- `recall.py`: words, links and optional embeddings return the few items of a board that bear on a message; `graph.context`
  returns an item's neighbourhood; `history.py` keeps changes; `same.py` decides same-or-new.
- Evidence so far is all on made-up cases written by the same author as the module (`bench/recall.yaml`, the order-desk
  learning runs): 26/30 recall with no model, 30/30 with embeddings; recall roughly matches a notes file at a quarter of the
  prompt size; it helps on large boards. None of this is a published benchmark, and "recall beats notes where notes no longer
  fit" is not shown.
- Extraction is only partly measured: entity typing (Re-DocRED people/organisations/places, PET business types). Relations,
  time, and updates to earlier facts, which conversations need, are not.

## Questions, kept separate

A memory system answers by four stages: ingest (text into the graph), retrieve (which items), assemble context (what the
model reads), answer. A wrong answer can come from any of them, so each stage gets its own measure and its own oracle.

1. **Retrieval:** given a question, are the evidence turns or items among the first k returned? (recall@k against the
   benchmark's own evidence labels; no answering model involved.)
2. **Context:** with the right evidence handed over (oracle retrieval), does the answering model get it right? Then with
   graphboard's context instead of the raw turns: same size or smaller, same accuracy?
3. **Ingest:** with oracle facts written into the graph, does retrieval plus context still answer? Then with extracted
   facts. The gap between the two is extraction's cost.
4. **End to end:** the benchmark's own score, against baselines.

## Benchmarks (verify each before use)

| Set | What it asks, from memory | Why it fits |
|---|---|---|
| LongMemEval | questions over long multi-session chat histories: extraction, multi-session reasoning, temporal reasoning, knowledge updates, abstention; evidence sessions labelled | the closest to graph memory: facts change, time matters, "I don't know" is an answer; Graphiti and Cognee were benchmarked on it |
| LoCoMo | question answering over very long conversations: single-hop, multi-hop, temporal, adversarial | evidence turns labelled, so retrieval can be scored alone |
| MemoryAgentBench | accurate retrieval, test-time learning, long-range understanding, selective forgetting (the abstract's four; not "conflict resolution" as first written) | covers learning over attempts, which the harness cares about |

Order: LoCoMo first (smallest, evidence turns believed labelled, so stages 1 and 2 can be scored without ingest), then LongMemEval's
smaller setting, then MemoryAgentBench. Sizes are unchecked; ask before each download.

Checked against the arXiv abstracts on 2026-12-06 (abstracts only, nothing downloaded; the full papers are still unread):
- LongMemEval (2410.10813, ICLR 2025): 500 questions in scalable user-assistant chat histories; the five abilities above.
  Not in the abstract: history sizes, the judge, whether evidence is labelled.
- LoCoMo (2402.17753): conversations of about 300 turns and 9K tokens on average, up to 35 sessions, built from personas and
  temporal event graphs and checked by human annotators; tasks are question answering, event summarisation and multimodal dialogue
  generation. Not in the abstract: counts, QA categories, scoring, evidence labels.
- MemoryAgentBench (2507.05257, Hu, Wang, McAuley): four competencies; existing long-context datasets turned into multi-turn form
  plus new ones. Not in the abstract: sizes, scoring.
**Still unverified, and the plan depends on them:** evidence labels in each set (stage 1 needs them) and each set's judge.

## Baselines, one run each, same answering model

1. **No memory:** the question alone (a floor; shows how much the benchmark needs memory).
2. **Whole history in the prompt**, where it fits (a ceiling for what the model can do with everything).
3. **Plain retrieval over the raw turns** (words, and embeddings) with no graph: what a graph has to beat.
4. **graphboard:** extract into the graph, `recall` + `graph.context`, answer.
5. **Published numbers** for Graphiti and Cognee, taken from their papers and marked as reported, not rerun.

graphboard's claim stays modest until it beats 3: the graph has to earn its place over plain retrieval, as the memory work
earlier showed it only matches a notes file.

## Measures

- Accuracy by the benchmark's own scorer. These often use a large model as judge; we use a free or local model instead and
  say so. Spot check a sample by hand.
- Context size in tokens per question, and model calls per question (decision-model questions counted separately: the
  harness's headline measure is System 2 calls over a stream).
- Latency, retrieval recall@k, and for abstention questions the false-answer rate.

## Procedure that protects the result

- Split fixed before any answer is seen, as with PET: a hash of the conversation id; tune on dev; read test once.
- Every setting (k, embedding model, wording) fixed in the plan file before the test run. Test results are not used to
  change them; a second look at test is a new, counted verdict (Morphogen's budget rule).
- Models: local decision model for typing and same-or-new; free APIs (Groq, Gemini) through the single gateway for
  answering; the Claude subscription is not used for runs. Report which model answered.
- No benchmark answers or gold in graphboard's own files that the system under test reads.

## What this needs built (small, in order)

1. A loader per benchmark that writes a neutral conversation file (turns, time stamps, evidence labels apart).
2. A scorer for stage 1 (retrieval recall@k) that runs with no model: the cheapest first result.
3. Ingest for conversations: facts with who, what, when, and "replaces an earlier fact" (knowledge updates). This is new
   extraction work, and the likely weak point.
4. Context assembly with provenance: each fact with its quote and date; recalled items marked as hypotheses.
5. The answering step and the judge, behind the gateway.

## Where the other projects fit

- The harness: ingest is a document-labelling environment (like `doclabel`) with rules and cache tiers in its cascade;
  answering is System 2.
- Morphogen: a cell over recorded retrieval (settings only first) judged on dev, one verdict on test; later retrieval code.
- Substrate: calls these through contracts; none of it is built there.

## Symbols and concepts (the owner's idea, 2026-12-06)

Idea: learn *concepts* and the *symbols* that point at them, so a word shared by several things resolves to the right one.
In graphboard's terms: items are the concepts; names and aliases are the symbols; `same.py` decides whether a mention is a known
concept or a new one. Test before building any model:
1. Measure how often a wrong merge or a missed link is the cause of a wrong benchmark answer (stage 3 against stage 2). If it
   is a small share, the idea waits.
2. A cheap first form needs no new model: embed the mention with its line, compare with each candidate concept's name,
   aliases and graph neighbours, and ask the decision model only when the top two are close. Score it on existing sets:
   Re-DocRED's mention clusters (`vertexSet`: mentions grouped into entities) and Abt-Buy, against `same.py` as it is.
3. The harness's small classifier (features, head, embedding of span and line; its plan 2b) is the same family and may be the
   same model, so the two uses should share one backend and one calibration.
Prior art to read first, cited from memory: entity linking (BLINK, GENRE, ReFinED), word-sense disambiguation, and knowledge-graph
embeddings.

## Open

- Whether conversation facts fit the typed-graph model without losing what recall needs (time, speaker, negation).
- How much of a benchmark's score is the answering model, not memory: stage 2 with oracle evidence tells us first.
- Cost: ingest of a long history is thousands of decision-model questions; measure on one conversation before any full run.

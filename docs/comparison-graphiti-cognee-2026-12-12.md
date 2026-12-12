# graphboard, Graphiti and Cognee: a comparison (2026-12-12)

Why this exists: on LongMemEval, plain BM25 beat graphboard's recall at finding the evidence (`bench/longmemeval.md`,
PR #8), and the owner stopped the evaluation to fix graphboard first, benchmarked against the two closest products.
Read from their repositories on 2026-12-12 (Graphiti `d34b01a`, 2026-12-11; Cognee `21d8e0f`, 2026-12-10; both
Apache-2.0, like graphboard) and Zep's paper (arXiv 2501.13956v1). Their scores are their own: neither has been rerun
here.

## What each one is

- **Graphiti** (Zep): a Python framework that builds a *temporal* graph from a stream of episodes (messages, JSON,
  text). Every fact is an edge with a validity window; a contradicted fact is invalidated, not deleted; every entity and
  fact traces back to the episodes that produced it. Its README says plainly it is "not an agent memory product": you
  supply the graph database (Neo4j, FalkorDB, Neptune, or the embedded Relate), the LLM and the embedder, and build the
  service. Zep, the paid product, is the service.
- **Cognee**: an "AI memory platform" with four verbs (`remember`, `recall`, `forget`, `improve`). It ingests documents,
  conversations and code into chunks, a graph and summaries; `recall` routes a question to one of 22 search types
  (chunks, lexical chunks, graph completion, temporal, Cypher, hybrid, agentic...); `improve` distils what happened in a
  session into lasting memory. Plugins for Claude Code and Codex run that loop for an agent. Storage is pluggable:
  Kuzu, Neo4j, Turso or a Postgres demo for the graph; pgvector, LanceDB or Turso for vectors. It also runs with no LLM
  key, extracting with a small local model (GLiNER).
- **graphboard**: a typed graph per board whose items *cite their sources* (a quote checked against the file), which a
  person reviews, approves and can undo (a hash-chained ledger). Packs give the vocabulary; the design module adds slots,
  options, parameters and rules; the memory pack and `recall.py` serve an agent. It maps systems and decisions, not only
  conversations.

## Features

| | graphboard | Graphiti | Cognee |
|---|---|---|---|
| **Unit of memory** | an item of a declared type, with fields, links and quotes | entity nodes, fact edges (triplets), episodes, communities | chunks, entities and relations, summaries, a global summary tree, sessions |
| **Change over time** | the old value moves to the item's `was:` with the day it stopped (`history.py`); `supersedes` in the memory pack | bi-temporal: when a fact was true (`valid_at`, `invalid_at`) and when the graph learned it (`expired_at`); automatic invalidation on contradiction | conflict handling (`modules/conflicts`), tombstones; session lessons distilled into memory |
| **Provenance** | a quote per claim, checked against the source line; `check` fails a quote that is not there | every fact links to its episodes | a provenance module (edge evidence, anchors, integrity) |
| **Who writes** | the agent or a pack tool proposes; checks run; a person approves (approval settings); ledger and undo | the LLM extracts on ingest, automatically | the LLM (or GLiNER) extracts on ingest, automatically; `improve` writes lessons |
| **Schema** | packs declare types and relations; an ontology grows in `board.yaml` | Pydantic entity and edge types, or learned | custom data models and ontologies, or learned |
| **Retrieval** | words (own scoring, no BM25), links (two hops at half weight each), embeddings optional and local only | hybrid: embeddings + BM25 + breadth-first graph search, fused by RRF, MMR, node distance, episode mentions or a cross-encoder | 22 routed strategies; the benchmarked one is hybrid (chunks + entities with relations + further facts) |
| **Model needed to ingest** | no (a person or agent writes items); extraction is a pack tool | yes, and it warns small models give broken schemas | yes, or local GLiNER with fewer features |
| **Store** | board folders; Postgres is the decided store (Substrate S-231) | a graph database | a graph store plus a vector store (pgvector possible) |
| **For agents** | an MCP server, a Claude Code plugin, the memory board injected by a hook | an MCP server | an MCP server, Claude Code and Codex plugins that run remember, recall and improve each turn |
| **For people** | the board view: items, graph, types, sources with cited lines, review, questions | none in Graphiti (Zep has a dashboard) | a local UI |
| **Beyond memory** | the design module (slots, options, `requires`, candidates, parameters, connections), roll-ups, impact, SPARQL, exports for Morphogen | no | code graphs; a "company brain" from docs, tickets and code |

## Benchmarks they use

| Benchmark | Who reports it | Their result, as they report it | Caveats they or others state |
|---|---|---|---|
| **DMR** (Deep Memory Retrieval, from MemGPT) | Zep | 94.8% with gpt-4-turbo against full conversation 94.4%; 98.2% with gpt-4o-mini against 98.0% | Zep's own paper calls it inadequate: 60 messages a conversation fit in any context window |
| **LongMemEval_s** (about 115k tokens a question) | Zep | gpt-4o: 71.2% against full context 60.2%, at 1.6k context tokens instead of 115k and 2.6 s instead of 28.9 s; gpt-4o-mini: 63.8% against 55.4% | worse than full context on single-session-assistant (80.4% against 94.6% with gpt-4o) and, with gpt-4o-mini, on knowledge-update; GPT-4o judge |
| **LoCoMo** (10 long two-person conversations, 1,986 questions) | Cognee; Zep; Mem0 | Cognee about 91% of the 1,762 it kept (85.2% of all 1,986), gpt-5-mini answering, gpt-5.1 judging | Cognee excluded open-domain and audit-flagged questions and gives half credit for half a list. Zep's LoCoMo score was disputed (Mem0's rerun 58.44%, Zep's revision 75.14%); one paper finds about 6.4% of LoCoMo's reference answers wrong and its usual judge lenient |
| **BEAM** (synthetic multi-session chats, ten abilities, rubric judge) | Cognee | 0.79 at 100k tokens on a held-out conversation; 0.67 at 10M, labelled exploratory (tuned on the questions it reports) | preliminary; per-type prompts |
| **HotpotQA**, 24 questions | Cognee (archived) | Cognee and Graphiti ahead of Mem0 | Cognee says its own setup was tuned and Graphiti's was not |
| **Graph-building quality** | Graphiti (`tests/evals`) | an LLM judge compares a baseline graph extraction with a candidate on LongMemEval's oracle sessions | a regression test for extraction, not a score |

What this says about benchmarking graphboard:

1. **Run every system ourselves, with the same answering model and judge.** Each vendor uses its own models, judge,
   prompts and exclusions, so their numbers cannot be set beside each other or beside ours. All three are open source
   and run locally; the free NIM models serve all three through Substrate's gateway.
2. **The baselines that matter are BM25 and full context**, not each other: Zep's paper shows full context winning on
   some question types, and BM25 beat graphboard here.
3. **Score retrieval separately from answering** (graphboard's stage 1). Graphiti and Cognee publish end-to-end scores
   only; evidence labels in LongMemEval and LoCoMo allow retrieval scores for all three.
4. **Benchmarks by what each claims:** LongMemEval_s (knowledge-update, temporal: Graphiti's claim, and the one
   graphboard's `was:` history should be tested on), LoCoMo with Cognee's published exclusion list and also without
   it, BEAM at 100k (contradiction resolution, event ordering). MemoryAgentBench (in `docs/recall-plan.md`) has
   selective forgetting, which none of them reports.
5. **One thing no memory benchmark measures is graphboard's claim**: that a person can see, check and correct what the
   agent believes, with a source for every claim. If it is the reason graphboard exists, it needs its own measure
   (for example: the share of answers whose cited quote supports them; the time a person needs to find and fix a wrong
   belief), or it stays an assertion.

## What to fix in graphboard first

1. **Recall: hybrid, not home-made words.** Take what both products converged on: BM25 and embeddings, fused by
   reciprocal rank, then graph expansion from the hits. BM25 beats graphboard's word scoring already (stage 1: any@1
   0.874 against 0.809). Postgres has no BM25 built in (its text ranking is not BM25): a BM25 extension or BM25
   computed in graphboard, measured before either is adopted (Substrate S-231).
2. **Facts that change: validity windows, not only a `was:` list.** Graphiti records when a fact was true and when the
   graph learned it, and answers "what was true then". graphboard keeps the stopped day only. Knowledge-update and
   temporal questions are where this shows.
3. **Ingest from conversation (stage 3).** Both products extract with a model on ingest; graphboard's LongMemEval run
   stored whole sessions as items, so the graph did nothing. Without extraction there is no graph to compare.
4. **Then benchmark the three** on LongMemEval_s and LoCoMo, retrieval and answers, same models, with BM25 and full
   context as baselines.

## A question for the owner: build or borrow the engine?

The simplest working path wins (Substrate CLAUDE.md, rule 4). Graphiti and Cognee have each spent a year on extraction,
temporal facts and hybrid retrieval; graphboard's distinct parts are elsewhere: cited quotes, approval and the ledger,
the board people work in, and the design module. Two ways forward:

- **Build** items 1 to 3 in graphboard, on Postgres. Keeps one store and one model of an item; the most work.
- **Borrow** an engine behind graphboard's recall contract and keep the board, citations and approval on top. Cognee
  fits the stack better (pgvector and a Postgres graph backend exist, though the Postgres graph is labelled a demo;
  it runs with no key); Graphiti needs a graph database Substrate does not run. Its cost: a second model of memory
  beside the board, which the owner avoids unless it earns its place.

Either way, the same benchmark decides: if a borrowed engine with graphboard's citations on top beats graphboard's
own recall, the borrowed one stays.

## Sources

- Graphiti: https://github.com/getzep/graphiti (README; `graphiti_core/search/search_config_recipes.py`; `tests/evals`)
- Zep's paper: https://arxiv.org/abs/2501.13956 (Tables 1 to 3, read 2026-12-12)
- Cognee: https://github.com/topoteretes/cognee (README; `evals/locomo/REPORT.md` revised 2026-11-19; `evals/beam/REPORT.md`
  preliminary; `cognee/modules/search/types/SearchType.py`; `cognee/infrastructure/databases`)
- Cognee's earlier comparison: https://www.cognee.ai/knowledge-graph-memory-benchmarks
- The LoCoMo disputes, as summarised by search (not read at the source): https://theaiengineer.substack.com/p/cognee-vs-zep-vs-mem0-vs-letta,
  https://mem0.ai/blog/state-of-ai-agent-memory-2026

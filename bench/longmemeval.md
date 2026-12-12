# LongMemEval: first run (2026-12-12)

The first published benchmark run, as `docs/recall-plan.md` orders it: retrieval alone first, then answering with each
arm's sessions. Data: `xiaowu0162/longmemeval-cleaned` on Hugging Face (MIT), `longmemeval_s_cleaned.json` (277 MB, 500
questions, a median of 48 sessions and about 490,000 characters of chat per question) and `longmemeval_oracle.json` (15 MB,
the evidence sessions only), in `bench/data/longmemeval/` (git-ignored; sha256 `d6f21ea9...` and `821a2034...`).

**What this is not.** One answering model, one judge model, both free NVIDIA NIM models, so the numbers do not compare
with published ones (the paper's judge is GPT-4o): compare the arms with each other. Each session is one item with its
turns as quotes and no links, so the arm called `recall` tests recall's word scoring, not the graph. No extraction into
the graph (stage 3) yet, and no Morphogen verdict.

## Stage 1: does recall find the evidence? (`bench/longmemeval.py`, no model)

470 questions (the 30 abstention questions left out), 71 s. A question counts at k when an evidence session
(`answer_session_ids`) is in the first k (`any`), or when all of them are (`all`).

| arm | any@1 | any@3 | any@5 | any@10 | all@1 | all@3 | all@5 | all@10 |
|---|---|---|---|---|---|---|---|---|
| recall (`recall.recall`, words only) | 0.809 | 0.930 | 0.964 | 0.983 | 0.270 | 0.740 | 0.834 | 0.902 |
| BM25 (k1 1.2, b 0.75, the same words) | 0.874 | 0.957 | 0.972 | 0.989 | 0.306 | 0.787 | 0.853 | 0.917 |

By question type, any@5 (recall / BM25): knowledge-update 1.000 / 1.000 (72), multi-session 0.975 / 0.983 (121),
single-session-assistant 1.000 / 1.000 (56), single-session-preference 0.767 / 0.867 (30), single-session-user 0.969 /
0.984 (64), temporal-reasoning 0.961 / 0.953 (127).

**Plain BM25 beats recall at every k**, most at the first place and on preference questions. By the plan's own rule
(graphboard's claim stays modest until it beats plain retrieval), recall does not earn its place here yet.

## Stages 2 and 4: does the model answer right? (`bench/longmemeval_answer.py`)

60 questions, 10 per question type, chosen by sha256 of the id (3 are abstention questions). Answerer and judge
`nim/z-ai/glm-5.3-flash` through Substrate's gateway (caller `graphboard:bench`); LongMemEval's own answer prompt
(natural-language sessions by date, step by step) and judge prompts. `recall` and `bm25` hand over their first 5
sessions.

| arm | right | knowledge-update | multi-session | single-session-assistant | single-session-preference | single-session-user | temporal-reasoning | prompt chars (median) |
|---|---|---|---|---|---|---|---|---|
| none (question only) | 0.09 (57) | 0.00 (10) | 0.10 (10) | 0.30 (10) | 0.00 (10) | 0.10 (10) | 0.00 (7) | 144 |
| oracle (evidence sessions) | 0.95 (58) | 0.80 (10) | 0.90 (10) | 1.00 (10) | 1.00 (10) | 1.00 (10) | 1.00 (8) | 19,130 |
| recall, first 5 | 0.88 (57) | 0.80 (10) | 0.60 (10) | 1.00 (10) | 0.90 (10) | 1.00 (10) | 1.00 (7) | 67,500 |
| BM25, first 5 | 0.91 (55) | 0.89 (9) | 0.70 (10) | 1.00 (10) | 0.89 (9) | 1.00 (10) | 1.00 (7) | 62,815 |

13 of the 240 answers are missing: NIM refused them with HTTP 429 (11 in the first run and all 13 on a rerun one at a
time, even for 150-character prompts, so a quota rather than prompt size). Rerun them with the same command once the
quota resets (the script resumes; delete the error rows first). With the evidence handed over, recall's answers were
right 89% of the time (55) and BM25's 93% (54).

The benchmark needs memory (9% with none), the answering model is not the limit (95% on the oracle sessions), and
retrieval costs a few points, multi-session most. The gap between recall and BM25 is small at this size and not tested
for significance.

## Next

- The 13 missing answers, then the whole 500 (about 4,000 calls at NIM's free rate: a day's quota or more).
- A second judge model, to check the judge against itself.
- The window against plain recall (`docs/boards-build-plan-2026-12-12.md` step 1), as a Morphogen cell with BM25 as
  the bar to beat, scored outside the candidate.
- Stage 3: extract sessions into a board and recall over items with links, so the graph itself is what is measured.

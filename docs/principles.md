# Principles (set with the owner, 2026-12-06)

Short and lasting. Session state belongs in `HANDOFF.md`; the wider framing is in `theory.md`.

## Three lenses on one store
A board is items with a type and properties, plus typed relations. There are three ways to slice it, and they are
views of that one store, not layers: **sets** (items by type), **tables** (items by their properties) and **graphs**
(items by their relations). Not covered by these: time (`was` history), per-claim provenance (evidence), ordering.
The "1D/2D/3D" picture is the owner's; a design review (Opus, same day) found it useful as a way to remember the three
views but wrong as dimensions. Next for the dashboard: a Table lens with each type's properties as columns, so
"no source" cells show at a glance.

## Catalogs and slots (the blueprint)
The board is a blueprint where parts can be swapped. A **slot** is a place a part fits; a **catalog** lists the
compatible **options** for a slot, for anything, including ontologies (a catalog of catalogs). It is computed over
the graph (`compat.py`: fits, fails, unknown) and lives in `packs/design`, not in the core. A catalog's members form a
set, but the concept is slot to options. Knowing what alternatives exist is how the agent finds changes it would
otherwise skip: it is part of self-mapping and self-maintenance, not a later extra.

## Never assume
Check the store first (`find`, `recall`, `catalog_find`), then research with citations, then write back: new members,
corrections, the change in history. `recalled` evidence is a hypothesis until checked. Not finding something is
"unknown" unless someone checked and said so. Keep it light: evidence trust (`stated | inferred | recalled`) and
`unknown` versus `fails` already carry most of this. Relations now carry their own proof (`proof: {relation: line}` or
`{"relation:target": line}`, read into `edge_proof`). No set-level "complete" flag for now: a completeness claim is one
more sourced item. The loop belongs in the agent skill, not the schema.

## Use existing benchmarks
Do not write our own tests where published ones exist. Search the catalog and the web first, and say what was searched
when building something custom. See `catalogs/seed` (`benchmarks`): LongMemEval, LoCoMo, MemoryAgentBench. Published
scores for graph memory are contested and often not better than full context or plain retrieval, so compare under one
scoring method and against those baselines. Ask before downloading.

## Extraction before benchmarks
Every benchmark and every client folder starts by turning text into a graph, so a recall score is meaningless if
extraction is weak. Pipeline, each stage testable alone: split (keep line numbers and dates), extract entities, then
edges (two passes, each with the quote guard), resolve duplicates cheap to semantic (exact, then candidates, the model
only for what is left; `same.py`), write through `edit_map`, measure the guard's counts. What Graphiti and Cognee do is
in the catalog (`extraction`). Extraction tests: Re-DocRED (corrected, still incomplete) as a sanity check, and
open-domain sets built from multi-hop QA.

## Models for tests
All through the one gateway (`./providers.py ~/mind`, keys in `.env`, free tiers only, made-up or public material
only). Working 2026-12-06: openrouter (Nemotron free), groq (`openai/gpt-oss-120b`, `openai/gpt-oss-20b`,
`qwen/qwen3.8-27b`), gemini (`gemini-3.5-flash-lite`; `gemini-2.5-flash` is closed to new users). Mistral ended its
free API and was removed. Cloudflare is not wired.

> **Removed 2026-12-12** (Substrate S-246, S-247): `extract.py`, `policy/` and the extraction benches (`bench/pet_*`, `bench/redocred*`, `bench/against.py`) are gone. Extraction now runs in Cognee (`graphboard_cognee/extractor.py`, NuExtract under the quote rule). The measurements below stay as the record; the code is at `578221f`.

## Measured on Re-DocRED (2026-12-06; `bench/redocred.py`, `bench/redocred_gliner.py`; dev_revised, 40 documents, seed 1)
Person / organisation / location entities (473), first mention each, sentence by sentence. Wikipedia text, three clean
types, one wording written before the data, so this does not yet say anything about business text.
- **extract.py** (spaCy + regex candidates, gate, three type questions to the decision model): 85% found and typed
  right end to end (86% with the gate line at 0.3). Candidates found 95% of gold things; the gate dropped 203 of 203
  dates and numbers; type accuracy 96%, and confidence separates: nothing wrong among 234 answers above 0.99.
  `calibrate.widest` found a 5% line at 0.957 (79% of answers, upper bound 2.7%), but that bound is in-sample: it was read off after scanning many cut-offs on the same data, so it is optimistic (see interface.md, standard section 9). The honest numbers are the held-out ones in the two-tier test below. Most type errors are DocRED's own
  labels (nationalities as LOC). Cost: about 6 candidates a sentence, 4 questions each, about 0.5 s a question.
- **GLiNER small v2.1, CPU** (`urchade/gliner_small-v2.1`, labels person / organization / location, exact span): 75% at
  threshold 0.5, 78% at 0.3, 37 ms a sentence, 2.4 spans a sentence. So extract.py is about 8 points better and about
  350 times slower. The decision model earns its cost only where GLiNER is unsure or wrong: the next test is GLiNER
  proposing and the decider verifying the doubtful ones, with GLiNER's score as one more thing to calibrate.
- Setup: `.venv-extract` (git-ignored) holds spaCy, CPU torch, gliner. On this machine an expired Hugging Face token
  makes public downloads fail with "not found": set `HF_HUB_DISABLE_IMPLICIT_TOKEN=1`.
- **GLiNER large v2.1, CPU** (same documents; 225 ms a sentence, 6 times the small one): exact span 78% at 0.5 and 79% at
  0.3. Counting a prediction that contains or is inside the gold span, it finds 462 of 473 and types 419 right (89%).
  So most of the gap to extract.py was span boundaries ("the Gulf of Mexico"), not understanding, and on this task
  GLiNER large is about as good as extract.py (85%, exact spans) at a fraction of the cost. extract.py's own numbers
  were scored on exact spans too, so compare the exact-span rows with each other and treat the loose row as the
  fairest view of what each one can do. The decision model has shown no accuracy edge on clean person / organisation /
  location text.
- **Two tiers** (`bench/redocred_tiers.py`; GLiNER large proposes, the decision model checks what GLiNER is unsure of;
  lines tuned on one half of the 40 documents and scored on the other, both ways, pooled; 473 entities; GLiNER spans
  matched loosely). At a 5% target: 399 right, 27 wrong, 47 left for a person, 969 decision-model questions. Tier 1
  kept 139 (133 right), the decision model decided 287 (266 right, 7% wrong), 36 stayed unsure. The same pipeline run
  with the decision model only (candidates, gate, type) got 400 right and needed about 8,700 questions (2,191
  candidates, four questions each): the same number right at about a ninth of the questions. At a 10% target:
  422 right, 40 wrong, 255 questions, no better than GLiNER alone (419 right, 43 wrong). Findings: the escalated
  cases are the hard ones, so the decision model's line tuned on all cases did not hold on them (7% wrong against 4%
  overall): fit lines on the cases that will be escalated, not on everything. GLiNER's confidence only reached a 5%
  line with all 40 documents (0.944), not with 20, so lines need a few hundred labelled answers each. "Decision model
  alone on the gold span" (455 right) is a ceiling, not a pipeline: it was handed the right span.

## Tiers in extract.py, and the business-text gap (2026-12-06)
`extract.py --proposer gliner --decider URL`: GLiNER large types each span from the board's type names, every span kept
goes to the decision model for the gate and one check of that type (one request), and anything it disagrees with or
GLiNER is unsure of gets the full type questions. Settings can sit in ROOT/graphboard.yaml under `extract:` (candidates,
proposer, gliner_model, decider). On the made-up Fernhill overview this ran in about 70 s against 200 s for the
decision model alone, with `Office`, `Workshop` and `Surveyor` (which GLiNER typed wrongly from names alone) moving to
the unsure list; `Team`, a table header, is still kept as an organisation. GLiNER's keep line (0.95) came from
person / organisation / location and does not transfer to the pack's types: it needs a line fitted on labels for these
types. No business gold has been scored yet. PET (catalog, `extraction`) is the published set for it: Actor, Activity
and Activity Data spans in 45 process descriptions. `bench/pet_gliner.py` is ready for it (GLiNER label styles: name,
gloss, definition; strict and overlap scoring) and was only run on the one example row printed on PET's card.

## PET (business process descriptions): first result, 2026-12-06

PET (Bellan et al., MIT, 45 documents; Actor, Activity, Activity Data). Recorded once with `bench/pet_record.py` (the decision
model's three type answers for every candidate span, gold kept in a separate file), replayed with `bench/pet_replay.py`
(no model). Split by a hash of the document name, fixed before any answer: 28 dev, 17 test. Policies chosen on dev, test
read once. A candidate's gold is the gold span sharing most tokens with it, else none. (First attempt scored on exact span
boundaries and was meaningless: PET spans carry determiners, GLiNER's do not; a recording bug in sentence offsets was also
found and fixed.)

- **GLiNER (large, definition-style labels) as the proposer is poor here:** a GLiNER span overlaps only 394 of 1,410 gold
  spans (recall 0.28), and it is weakest on activities.
- **On the spans GLiNER proposed** (headline, 206 test spans): decision model alone 0.660, GLiNER alone 0.568, two tiers 0.650
  but with 174 of 206 spans still sent to the decider, so no saving. Tier one does not pay off on business text.
- **With oracle candidates** (all spans, no `proposed`, ceiling, 617 test spans): decision model alone 0.835.
- The decision model is better than GLiNER on these business types, the opposite of Re-DocRED's person/organisation/place
  result. Indicative only: 17 test documents, one wording, thresholds from dev; the interval is wide. Candidate proposal
  (recall 0.28) is the bottleneck, not typing, so the next question is candidates for verb-phrase activities, not the
  type check.

### Single choice with `none` in the same question (PET, 2026-12-06)

The harness found that a separate "type or none?" question made the decision model say none for most spans, and that one
choice among the types plus `none` fixed it. Tested here on PET with argmax (no threshold fitted, so nothing tuned on test),
against our three separate type questions at 0.5:

| set | split | n | single choice | three questions |
|---|---|---|---|---|
| headline | dev | 364 | 0.772 | 0.755 |
| headline | test | 206 | 0.646 | 0.665 |
| ceiling | dev | 1169 | 0.837 | 0.856 |
| ceiling | test | 617 | 0.746 | 0.796 |

No gain on PET; on the larger ceiling test set it is worse (0.746 against 0.796). The harness's problem (a separate gate
asked before the types are in view) is real, but our three questions have no separate gate, so there was nothing to fix
here. It also took far longer to record (about an hour for 1,786 spans, against minutes for the three questions), though
other work shared the machine, so that timing is not a clean measure. One run, one wording: the `none` description was
not tuned. Keep the three questions; the single choice is not worth switching to on this evidence.

### Candidate proposal on PET (2026-12-06, `bench/pet_candidates.py`)

Overlap recall (a proposed span shares a token with a gold span of that type), all 1,410 gold spans, no gold used to build
the candidates:

| source | recall | Actor | Activity | Activity Data | candidates per gold span |
|---|---|---|---|---|---|
| GLiNER large (definition labels) | 0.279 | 0.65 | 0.00 | 0.22 | 0.40 |
| spaCy noun chunks | 0.660 | 1.00 | 0.05 | 1.00 | 1.31 |
| spaCy verbs | 0.363 | 0.00 | 0.95 | 0.07 | 0.79 |
| noun chunks + verbs | **0.994** | 1.00 | 0.99 | 1.00 | 2.10 |

GLiNER found no activities at all (they are verbs; it looks for entities). Plain parsing covers nearly every gold span with
about two decider questions per gold span. Caveats: overlap is generous (a long chunk touching a gold span counts), boundaries
are not scored here, and PET's text is short and plain, which suits the parser. Next: record the decision model on these
candidates and score end to end, with the same dev/test split.

### Reconciling with the harness's PET run (2026-12-06)

The harness ran its live decision model once on test (single choice, `not_an_entity` among the types): ceiling 0.760, headline
0.641. Our replay gave 0.835 and 0.660, and the difference is not a bug:
- The 0.835 used a threshold chosen on dev (0.05), which never answers "none": all 60 non-gold test candidates are wrong and it
  scores 0.925 on the other 557. At a fixed 0.5 the same answers give 0.796 (0.853 on non-gold-excluded spans).
- The harness asks one choice question; we asked three yes/no questions. Our single-choice replay (argmax) gives 0.746
  overall and 0.806 on spans with a gold type, close to its 0.760 and 0.824. Three separate questions beat the single choice
  by about 5 points on spans with a gold type.
- Both agree the model almost never answers "none" (11 of 60 right here, 10 of 60 there), and that Activity Data drops from dev to
  test (about 0.78 to 0.49 in the harness's run), so rules fitted on dev for it are suspect.
Lesson: report a policy's accuracy at its default alongside a dev-tuned one, and say which candidates are counted.

### PET with spaCy candidates, end to end (2026-12-06; `bench/pet_record2.py`, `pet_spacy_files.py`, `pet_cache.py`)

3,029 candidates (noun chunks and verbs; 2,078 dev, 951 test; the same hash split), the decision model's three yes/no
answers recorded for each, overlap gold. 49% (dev) and 42% (test) of candidates are not gold spans, so telling an item from a
non-item matters as much as typing:

| threshold | dev overall | dev gold-typed | dev none right | test overall | test gold-typed | test none right |
|---|---|---|---|---|---|---|
| 0.05 (never none) | 0.531 | 0.922 | 126/1017 | 0.562 | 0.897 | 37/397 |
| 0.5 | 0.707 | 0.849 | 569/1017 | 0.676 | 0.778 | 212/397 |
| 0.8 (best overall on dev) | 0.735 | 0.776 | 704/1017 | 0.650 | 0.650 | 258/397 |

The dev-best threshold does not carry to test (0.735 to 0.650); the fixed 0.5 does better on test. Typing real items drops from
0.85 (dev) to 0.78 (test). Calibration through the harness: threshold 1.01 for write (nothing meets 3% held back).

A cache keyed on (situation, head lemma), fed by correct answers (a ceiling): within a document 38% hit and 76% agree; dev to
test 32% hit and 72% agree; verbs and subjects best (86% and 84% in one setting). Far below a write bound, so at most a
`proposed` prior. Its errors are the same lemma being an item in one place and not another, the none-detection problem.

### The harness's span classifier on PET (its run, 2026-12-06; report in `../Dual-Process Harness/runs/span-classifier-pet/`)

Softmax regression over parser features, head lemma, the decision model's two scores and two embeddings (span; line with the span
marked), fitted on dev, dev scores out-of-fold by document, judged once on the 951 spaCy test candidates. Embedder
embeddinggemma-300m, named in the bound.

| test, argmax, ungated | overall | non-items caught | typing real items |
|---|---|---|---|
| classifier | 0.718 | 268/397 = 0.675 | 0.749 |
| decision model alone at 0.5 | 0.676 | 212/397 = 0.534 | 0.778 |
| classifier without the decision model's scores | 0.710 | 282/397 = 0.710 | 0.709 |

- A clear gain on telling items from non-items (+14 points, +18 without the scores) at some cost in typing.
- Gates: nothing passes 3%. At 10% pooled, the classifier passes on dev (held-back upper bound 0.0945 over 1,042) and runs
  475 of 951 on test, but 67 of 475 (14.1%, Wilson upper 0.175) are wrong, so **the dev bound did not hold on test.** The
  decision model alone passes nothing at 10%. Not admitted at write.
- My first reading was wrong. I guessed the Wilson bound failed because errors cluster by document. The harness checked: a
  cluster bootstrap over the 28 dev documents gives a 95th percentile of 0.088 (gemma) and 0.094 (nomic), below the Wilson upper
  bounds (0.095, 0.101), with per-document error rates from 0.00 to about 0.20 and a design effect under 1. So within dev the
  Wilson bound is, if anything, conservative. The 14.1% on test is a **shift from dev to test** that no resampling of dev can show.
  Admission flipping between two embedders of equal accuracy (0.0945 against 0.101 around a 0.10 line) is a boundary effect, not
  a difference between them. The remedy is a gate that accounts for shift (a margin learned from leave-documents-out variation) or
  online checking against System 2 on each new document, which is the harness's next step.

## Same-or-new on Re-DocRED mention clusters (2026-12-06; `bench/redocred_same.py`, 40 documents, seed 1)

`same.py`'s own machinery (`likeliest`, `ask`, the shipped lines 0.845 / 0.05) against DocRED's own clusters, document by document in
reading order, with gold types as an oracle. Not pairs we made up. 833 mentions of people, organisations, places and misc things:

| mention | n | correct | wrong | held for the user | string-only baseline |
|---|---|---|---|---|---|
| first mention of an entity (should be new) | 582 | 476 correct new | 17 wrongly merged | 89 | 578 right, 4 wrong |
| exact repeat of a name already seen | 185 | 135 correct merge | 4 wrong merges, 2 missed | 44 | 184 right, 1 wrong |
| a new name for a known entity | 66 | 51 correct merge | 0 wrong, 2 missed | 13 | 0 right (cannot link) |

- A same-normalised-name rule is better than the decision model on first mentions and exact repeats (99% against 82% and 73%
  right with the rest held). The decision model adds something in one place only: new names for known things, where it merges
  51 of 66 with no wrong merge and holds 13.
- The price: 17 first mentions wrongly merged into an existing item (2.9%), which `same.py` would do without asking, and 102
  items held for a person, against 66 missed links with strings alone. Rules first, decision model on what the rules cannot
  link, is the right order, but this is not yet a clear win; a wrong merge is worse than a missed link.
- So disambiguation errors exist and are concentrated in two places: wrong merges of look-alikes and the held middle. That is what
  the concept-and-symbol idea would have to improve, and now there is a number to beat. Caveats: gold types given to `same.py`
  (the real pipeline types with about 96% accuracy), one seed, one wording, shipped lines not tuned for this data.

### An embedding step before the decision model, same 833 mentions (2026-12-06; `bench/redocred_same_embed.py`, embeddinggemma-300m)

The cheap first form of the symbols-and-concepts idea: embed the mention (name, and name with its sentence) and each candidate
entity (title and aliases, and title with its first sentence), average the two cosine similarities, and use it before the
decision model. Thresholds fitted on one half of the documents and scored on the other, then swapped (cost: wrong merge 5,
missed link 2, held for a person 1; a first grid hit its edge, so it was widened).

| policy | right | wrong merge | missed link | held | cost |
|---|---|---|---|---|---|
| string only | 763 | 4 | 66 | 0 | **152** |
| decision model after strings (shipped lines) | 712 | 21 | 2 | 98 | 207 |
| embeddings only after strings | 763 | 6 | 64 | 0 | 158 |
| embeddings, then the decision model when unsure | 752 | 9 | 49 | 23 | 166 |

- Embeddings alone do not separate the hard cases: they land where strings do (the chosen lines ended near the top of the
  similarity range). Combined with the decision model they cut its wrong merges (21 to 9) and held items (98 to 23), but give
  back most of its missed-link recovery (2 to 49).
- Under these weights, strings win. The weights decide it: with a missed link costing 10 (wrong merge 5, held 1) the decision
  model wins (223 against 680 for strings and 558 for embeddings plus the decision model). Which is right depends on what a
  missed link costs a user, which nobody has measured.
- So this cheap form does not beat what exists. A learned model of symbols and concepts would have to separate new names for a
  known thing from look-alikes better than name and context similarity does. One embedder, one run, shipped wording, gold
  types as an oracle; the embedder is a dimension not searched here (the cache is keyed by text, so do not mix embedders in it).

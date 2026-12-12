# The window's ranking against plain recall (2026-12-12)

`bench/window_vs_recall.py`, on `bench/recall.yaml` (maps built by `recall_score.seed`: 300 padding items, the same
shuffle; cases scored by `recall_score.measure`). Run with test.sh's uv line
(`uv run --offline --no-project --python 3.12 --with pyyaml --with networkx==3.7 --with rdflib==7.6.0 --with mcp==2.3.0`);
recall_score.py needs nothing beyond those (pyyaml, networkx, rdflib), all in the cache. About 15 s.

**What this is not.** These are made-up cases written by the module's author, not a published benchmark. No Morphogen
verdict was taken. The published options are LongMemEval (MIT; its S file is about 264 MB and needs a download that has
not been approved) and LoCoMo (CC BY-NC 4.0; 10 conversations, too few groups for Morphogen's sign test); neither was run.

**Why near-identical numbers are expected.** The window's ranked part is recall's score times salience (1 for every
item here: no window state) with a date tie-break, then the id. Budget k is the first k of each ranking (checked for
`window.rank`, which is a sorted list cut at the budget).

| half | arm | @5 | @10 | @20 | whole | crowded | quiet |
|---|---|---|---|---|---|---|---|
| tune (34 cases) | recall | 0.86 | 0.87 | 0.87 | 27/31 | 1/9 | 0.0 |
| | recall, no earlier turns | 0.80 | 0.81 | 0.81 | 25/31 | 1/9 | 0.0 |
| | window | 0.80 | 0.81 | 0.84 | 26/31 | 1/9 | 20.0 |
| held (32 cases) | recall | 0.81 | 0.85 | 0.87 | 26/30 | 2/7 | 0.0 |
| | recall, no earlier turns | 0.74 | 0.82 | 0.83 | 25/30 | 2/7 | 0.0 |
| | window | 0.74 | 0.82 | 0.83 | 25/30 | 2/7 | 20.0 |

A/A (recall against itself, run twice): identical on both halves. The recall rows equal `recall_score.py`'s `recall` arm.

Where they differ:
- **Follow-ups** (t-follow-it, t-follow-she, h-follow-it, h-follow-he): `window.rank` takes only the message, not the
  earlier turns, so "how old is it?" loses the kayak. Against recall without earlier turns the held half is identical.
- **t-syn-pet**: recall finds nothing for "puppy ... stroll"; the window fills its budget with unscored items, all
  undated, so by id, and `biscuit` sorts early. Luck, not ranking.
- **quiet**: for small talk recall sends nothing; the window fills the budget (20 items). The full `window()` sends
  what the budget allows too; whether that matters for small talk is not measured here.

## After the ranking fix (2026-12-12, same day)

`window.rank` now takes the earlier turns (`said`) as recall does, and an item recall scores at 0 no longer enters the
ranked part, so small talk brings nothing. On both halves the window's ranking is now identical to recall's
(tune: @5 0.86, @10 0.87, @20 0.87, whole 27/31; held: @5 0.81, @10 0.85, @20 0.87, whole 26/30; quiet 0; 0 cases
differ). It ties: with no salience set, the window's ranked part is recall's. It does not beat recall, and nothing here
is a published benchmark. What the window adds over recall (always-in goals, tasks and pinned claims, the budget,
untrusted marking, the see line) is not what these cases measure.

# Requests from the Dual-Process Harness (2026-12-07) [proposal]

Written by the harness session at the owner's request, for graphboard's next session to weigh. Nothing here is decided;
the owner decides. The projects meet through files and wires only (`docs/interface.md`); none of this asks graphboard to
import harness code.

## Why now

The harness (`../Dual-Process Harness`) found that what a skill compiles into is a graph: the tests an action needs and
which source answers each (a rule, a lookup, a decision model, System 2), a belief state over facts with learned
transitions, a nearest-neighbour memory of past decisions, and the questions found by distillation. Its proposal for
shipping that is `s1-specs/skill-graph.md` there: a property-graph core in JSON lines (graphboard's own row shape), an
optional embeddings sidecar, and an RDF projection for SPARQL and crisp checks. It also found that many questions an
agent asks are answered by a *query* rather than a model (plan.md §2c, "Questions become queries").

## Requests, most valuable first

1. **Properties on edges.** `graph/edges.jsonl` rows are `source`, `relation`, `target`. Add an optional `fields`
   object (probabilities, counts, thresholds, provenance). In Turtle: RDF 1.2 triple terms where rdflib supports them,
   else reification. This is the one change the shared format needs; everything else can sit on it.
2. **The experience pack's learned rules as edges.** It already learns what each action changes by counting over
   harness traces. Written as `transition` edges (fact to fact under an action) with their counts as a Dirichlet
   posterior, they are the same object as the harness's plan §2d step 5, so neither project builds it twice.
3. **An embeddings sidecar.** `graph/embeddings/<model>.jsonl` (`id`, `vector`), the model named and pinned. Optional;
   it enables similarity edges and kNN.
4. **A query answered in the decision wire's shape.** graphboard already serves SPARQL over MCP. If a query could be
   registered against a typed question and return a wire answer (`choice` with probabilities, `noul`, `score`; facts
   with probability 1), the harness could use a graph query as one more answer source in its cascade, routed before
   the decision model.

## Edge and node types the harness would use (first cut)

Nodes: `action` (risk), `test` (typed question), `fact`, `source` (pinned), `state` (kNN exemplar), `question`.
Edges with `fields`: `requires` (action → test: threshold), `answeredBy` (test → source: calibration id, error bound),
`dependsOn` (fact → fact), `transition` (fact → fact, by action: counts), `settles` (action → fact), `similar`
(state → state: cosine, model). These could live in a harness pack's ontology rather than graphboard's core.

## Not asked

No change to graphboard's maps, approval, or UI. No harness code inside graphboard. Graders, labels and gold never
enter a shared graph (the harness's sealing rule).

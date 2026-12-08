# Requests from the Dual-Process Harness (2026-12-07) [built in part]

**Built the same day**: 1 as `link_fields` on the item, `fields` on exported edges; 2 as `transition` links,
`fields: {prior: 1, counts: {action: {signature: {effect: n}}}}`, the signature being the rule's conditions, and `changes` alike with typed `old -> new` outcomes (appearances as `absent -> value` under the signature `absent`); 3 as
`engine.py` on Postgres + pgvector (the owner chose Postgres over LadybugDB), a library with no wire and no `query` yet;
4 as `queries.yaml` and `POST /c/<map>/v1/systemone`, leaving unanswerable questions out of `answers`.

Written by the harness session at the owner's request, for graphboard's next session to weigh. Nothing here is decided;
the owner decides. The projects meet through files and wires only (`docs/interface.md`); none of this asks graphboard to
import harness code.

Also built: `state.facts` ({nodes, edges}) queried with the board for one call, and `known:` on a query.

Asked later, not built: a check that no grader, label, gold or reward edge or field is in an exported graph.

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
3. **Vectors as a stored, indexed property** (revised the same day, after the owner's point below): not a sidecar file
   but an operation (`embed`, `nearest`) the backend implements, the embedding model named and pinned. In the
   interchange export they may still travel as `embeddings/<model>.jsonl`.
4. **A query answered in the decision wire's shape.** graphboard already serves SPARQL over MCP. If a query could be
   registered against a typed question and return a wire answer (`choice` with probabilities, `noul`, `score`; facts
   with probability 1), the harness could use a graph query as one more answer source in its cascade, routed before
   the decision model.

## Operations, not files (the owner, 2026-12-07)

The product is a graph indexing other things; backends stay swappable because operations are abstracted, and each
operation is implemented per backend. So the JSON-lines files are interchange (what a skill ships, what any backend
imports and exports), not storage, and an engine that does several jobs at once is preferred over sidecars. The
harness would need these operations, each with a reference implementation and an engine one:
`upsert_node`, `upsert_edge` (with fields), `neighbours`, `query` (Cypher or SPARQL, by backend), `nearest` (vectors),
`count` (increment a transition's counts), `export` / `import` (JSON lines, Turtle). A first engine candidate:
LadybugDB (embedded Kùzu fork, MIT: property graph, Cypher and a vector index in one process); not verified against
these operations.

## Edge and node types the harness would use (first cut)

Nodes: `action` (risk), `test` (typed question), `fact`, `source` (pinned), `state` (kNN exemplar), `question`.
Edges with `fields`: `requires` (action → test: threshold), `answeredBy` (test → source: calibration id, error bound),
`dependsOn` (fact → fact), `transition` (fact → fact, by action: counts), `settles` (action → fact), `similar`
(state → state: cosine, model). These could live in a harness pack's ontology rather than graphboard's core.

## Not asked

No change to graphboard's boards, approval, or UI. No harness code inside graphboard. Graders, labels and gold never
enter a shared graph (the harness's sealing rule).

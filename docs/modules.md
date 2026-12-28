# Modules

Graphboard is a small core with modules round it. The page **Modules** and `GET /api/modules` list what this one has.

| Kind | Does | To add one |
| --- | --- | --- |
| source | reads something outside into the graph | a module with `Graphboard.Source`; or any program that calls `POST /api/add` |
| ontology | says which kinds there are | take a published one on the page Ontologies, or `POST /api/vocabularies` |
| encoder | turns texts into numbers, or grades them | a server with `/v1/embeddings` or `/v1/rerank`, and its address in a setting |
| step | is told what changed, and may add to the graph | any HTTP server ([steps.md](steps.md)), or a module with `Graphboard.Step` |
| policy | when this happens and that is so, tells somebody | nothing to write, only to say: a step with a `policy` ([steps.md](steps.md#a-policy-a-step-without-a-program)) |
| action | what may be done about a thing | nothing to write, only to say: `POST /api/actions` |
| exporter | writes the graph in a form that others read | not open yet: ontologies and boards as Turtle are built in |
| view | answers a question as text for a model | not open yet: `about` is built in |
| Postgres extension | what the database can do | comes with the database image; it cannot be added while it runs |

Agents and their skills are not modules here. They run in a harness and reach the graph over MCP ([mcp.md](mcp.md)).

## Which parts could be another program

Postgres does it all by default. This is what stands between that and another choice. Only what is marked **yes** works today.

| Part | Today | Can it be swapped? |
| --- | --- | --- |
| embedder, grader, model that reads texts | servers over HTTP | **yes**, by an address and a model name |
| steps and sources | in the server, or programs over HTTP | **yes** |
| Postgres on another machine | `GRAPHBOARD_DATABASE_URL` | **yes**, if it has all four extensions and gives a superuser |
| graph queries | pgGraph | not yet. Only `/api/gql` reads it, so it is the first to make optional; a managed Postgres often will not have it |
| vectors | pgvector, in the same query as words and names | not yet. It needs an interface of three calls: keep, forget, nearest |
| change stream to other machines | a table and `NOTIFY`, read over `GET /api/changes` | a bridge to a queue can be written as a reader of that address |
| the store itself | tables, functions and row security | not planned. Access, the change log and the ends of links are kept by Postgres, so another store would have to promise the same: the table in [spec.md](spec.md) and its tests are that contract |

Whatever takes the place of a part has to pass the tests of its interface, also those that ask as somebody who may not.

# Graphboard

One graph that programs and people write to and read from at once, and that says what changed. It is Postgres, with
[pgvector](https://github.com/pgvector/pgvector) and [pgGraph](https://github.com/evokoa/pggraph), behind a small Elixir server
and a live page.

![The page: an assistant on one side, and on the other the graph, with what it has in mind lit and what it has just added](docs/page.jpg)

- **Things and links**, each of a kind that the ontology names, and each `confirmed` or `provisional`; **documents**, in passages
  tied to the things they name. They are kept in **boards**, which are shared or kept apart.
- **Recall** by words, by the things a question names and, with an embedder, by likeness; **neighbours** a few links out; **views**, which are text for a model's
  context with where each line is from; **graph queries** in GQL.
- **Every change, in order**, to whoever follows: a page, an agent, another program. None is missed, also after a time away.
- **Steps**: programs in any language that are sent the changes they want and answer with what to add, which may be what the next step
  wants. [docs/steps.md](docs/steps.md) has one in 25 lines.
- **For agents**: any harness that speaks MCP (Claude Code, Qwen Code and others) can use it as its memory, and be told when a board
  changes. [docs/mcp.md](docs/mcp.md) says how to connect one.
- **Who says so, and what is believed**: when a sheet and a mail disagree, each board chooses how that is settled (the newest, the most trusted, all weighed), and what stays
  too close is an open question. Trust in a source moves with how often its word turned out right.
- **Services**: what an API holds becomes tables in a watched folder, by a file of settings and no code (`connect/`, with dlt).
- **A page to watch it on.** What an agent has in mind glows, what it adds is marked as its own, and a slider plays the board from its start.
  A chat with the agent can be beside it.
- **People, agents, roles and keys.** What each may see and change is kept by Postgres itself (row security), so no interface can forget it.
  So are passwords and sessions, for signing in to the page.
- **No model is needed.** Git, decisions, a folder of papers, a system's model in SysML and an agent's ledger state their own links; known names are looked up.

It is new (2026-12-22). [docs/spec.md](docs/spec.md) says what each interface promises and what comes next, and
[catalog-info.yaml](catalog-info.yaml) is the map of its parts.

## Run it

    podman build -t graphboard-db db && podman build -t graphboard .
    podman network create graphboard
    podman run -d --name graphboard-db --network graphboard -e POSTGRES_PASSWORD -v graphboard:/var/lib/postgresql/data graphboard-db
    podman run -d --name graphboard --network graphboard -p 127.0.0.1:8120:8120 -e GRAPHBOARD_DATABASE_URL -e GRAPHBOARD_OWNER_KEY graphboard

`GRAPHBOARD_DATABASE_URL` is `postgres://postgres:PASSWORD@graphboard-db/postgres`, and `GRAPHBOARD_OWNER_KEY` a long random text: it is
the key of `owner` (`GRAPHBOARD_OWNER`), who sees everything. The superuser is used only while the server starts; after that the server has
a login of its own that may do little by itself. Open http://127.0.0.1:8120 and sign in with that name and key. Under your name there
(`/people`) you choose a password, give others access to your boards, and add people, agents and roles.
Then read something in; `bin/graphboard-load` says how (`lib/graphboard/load.ex`), and needs Elixir here.

A folder of papers (PDF, Word, text, Markdown), saved mails (.eml) and spreadsheets (.xlsx, .csv, .tsv) is best read through the image, which has what that needs and sees nothing but the folder. With
the key of somebody who may write to the board `papers` in `GRAPHBOARD_KEY`:

    podman run --rm --userns=keep-id:uid=1000,gid=1000 --network graphboard -v ~/Documents:/papers:ro -e GRAPHBOARD_KEY \
      graphboard /app/bin/graphboard eval 'Graphboard.Load.main(~w(http://graphboard:8120 folder /papers office))'

`office` is the name that the folder has in the graph. Again, it takes in what changed and forgets what is gone. It says which files it could not read,
and why ([docs/spec.md](docs/spec.md#a-folder-of-papers)). With `watch folder /papers office` instead of `folder /papers office` it goes on, and
takes in each change within seconds.

With `GRAPHBOARD_EMBEDDER_URL` (a server with OpenAI's `/v1/embeddings` and vectors of 1,024 numbers, such as llama.cpp with
Qwen3-Embedding-0.6B) there is a step `embed`; give it `write` on the boards that recall should search by likeness.
A recall asks its `/health` first: when it is away or still starting, words and names answer
alone, at once. `GRAPHBOARD_EMBEDDER_WAIT` (5000 ms) is the most that is waited for one that is well but does not answer, and `GRAPHBOARD_PASSAGE_CHARS` (1200)
about how long a passage is, in what is added from then on.

What should be so is said once and then watched, of anything in the graph: an invoice is paid within 30 days, each part has an owner, what runs works,
payments go on coming ([docs/spec.md](docs/spec.md#what-should-be-so-and-is-not)). `GRAPHBOARD_TIME_ZONE`, such as `America/Los_Angeles`, says where a day begins (UTC).

What may be done about it is an action: `expect it later` and `draft a follow-up` come with it, and a board turns on those it wants. An agent proposes, a person says yes
or no, and each is kept with who and when ([docs/spec.md](docs/spec.md#what-may-be-done-about-it)). Nothing is sent to anybody yet.

Programs use the API in `lib/graphboard/web/api.ex`, with the key as a bearer token:

    POST /api/add         {"board": "work", "nodes": [{"type": "Project", "key": "x", "name": "X"}], "edges": [], "documents": []}
    POST /api/recall      {"query": "what did we decide about X?"}
    POST /api/view        {"text": "what is X?"}
    POST /api/boards      {"board": "work", "visibility": "public"}
    GET  /api/changes     ?after=CURSOR&wait=25
    POST /api/steps       {"name": "mine", "runs": "http://127.0.0.1:9000", "wants": {"what": ["document"]}}

In another Elixir program it is one child of a supervisor, with the same settings as options and no container of its own
(`lib/graphboard.ex`): `{Graphboard, url: fn -> ... end, key: fn -> ... end, port: 8120}`.
An Elixir program that also runs an agent can put the chat with it beside the graph, and what it has in mind on it as light:
[docs/spec.md](docs/spec.md#the-page).

`./test.sh` runs the tests against a database of their own.

## For Cognee

`graphboard_cognee/` is the extractor that [Substrate](https://github.com/OpenReplicant/Substrate) runs in
[Cognee](https://github.com/topoteretes/cognee), with NuExtract 2.0: an entity, and both ends of a relation, must appear word for
word in the passage. It stays until this graph recalls at least as well as Cognee does on the same questions. `./test.sh cognee` tests it.

What Graphboard was before is at the tags `archive/boards-1`, `archive/app-1` and `archive/app-2`. Apache-2.0 (`LICENSE`).

# Running Graphboard

[The README](../README.md) starts it with `compose.yaml`. Where this says `docker compose`, `podman compose` does the same.

## Settings

| Variable | Is | Without it |
| --- | --- | --- |
| `GRAPHBOARD_DATABASE_URL` | `postgres://USER:PASSWORD@HOST/DATABASE`, a superuser | nothing starts; `compose.yaml` makes it |
| `GRAPHBOARD_OWNER_KEY` | a long random text, the key of the owner, who sees everything | the owner is as the database has them; `compose.yaml` makes it |
| `GRAPHBOARD_OWNER` | the owner's name | `owner` |
| `GRAPHBOARD_PORT`, `GRAPHBOARD_BIND` | where it listens | 8120, 127.0.0.1 (the image: 0.0.0.0) |
| `GRAPHBOARD_HOST_PORT` | `compose.yaml`: the port on this machine | 8120 |
| `GRAPHBOARD_TIME_ZONE` | such as `America/Los_Angeles`, where a day begins | UTC |
| `GRAPHBOARD_EMBEDDER_URL` | a server with OpenAI's `/v1/embeddings` | recall goes by words and names |
| `GRAPHBOARD_EMBEDDER_MODEL` | the model asked for there | `qwen3-embedding-0.6b` |
| `GRAPHBOARD_EMBEDDER_WAIT` | the most that a recall waits for it, ms | 5000 |
| `GRAPHBOARD_PASSAGE_CHARS` | about how long a passage is, for what is added from then on | 1200 |

`compose.yaml` passes on `GRAPHBOARD_HOST_PORT`, `GRAPHBOARD_EMBEDDER_URL` and `GRAPHBOARD_TIME_ZONE`; put others under `environment:` there.
The superuser is used only while the server starts; after that the server has a login of its own that may do little by itself.

**Likeness.** The vectors have 1,024 numbers, as llama.cpp gives them with Qwen3-Embedding-0.6B. With `GRAPHBOARD_EMBEDDER_URL` set there is a
step `embed`; give it `write` on the boards that recall should search by likeness. A recall asks the server's `/health` first: when it is away or
still starting, words and names answer alone, at once.

**People.** Under your name on the page (`/people`) you choose a password, give others access to your boards, and add people, agents and roles.

## Without Compose

Give `POSTGRES_PASSWORD`, `GRAPHBOARD_DATABASE_URL` (`postgres://postgres:PASSWORD@graphboard-db/postgres`) and `GRAPHBOARD_OWNER_KEY` in the
environment, then:

    podman build -t graphboard-db db && podman build -t graphboard .
    podman network create graphboard
    podman run -d --name graphboard-db --network graphboard -e POSTGRES_PASSWORD -v graphboard:/var/lib/postgresql/data graphboard-db
    podman run -d --name graphboard --network graphboard -p 127.0.0.1:8120:8120 -e GRAPHBOARD_DATABASE_URL -e GRAPHBOARD_OWNER_KEY graphboard

With Docker, add `-f db/Containerfile` and `-f Containerfile` to the two builds.

## Reading your own files in

`bin/graphboard-load URL SOURCE ...` reads over the API, with the key of somebody who may write in `GRAPHBOARD_KEY`. It needs Elixir 1.18 here,
and `mix deps.get` once. The sources are `git`, `decisions`, `ledger`, `folder` and `sysml`; `lib/graphboard/load.ex` says what each takes.

A folder of papers (PDF, Word, text, Markdown), saved mails (.eml) and spreadsheets (.xlsx, .csv, .tsv) is best read through the image, which
has what that needs and sees nothing of your files but the folder:

    docker compose run --rm --no-deps -v ~/Documents:/papers:ro -e GRAPHBOARD_KEY graphboard \
      /app/bin/graphboard eval 'Graphboard.Load.main(~w(http://graphboard:8120 folder /papers office))'

`office` is the name that the folder has in the graph. Run again, it takes in what changed and forgets what is gone. It says which files it
could not read, and why ([spec.md](spec.md#a-folder-of-papers)). With `watch folder /papers office` instead of `folder /papers office` it goes on,
and takes in each change within seconds. The files must be readable to user 1000 of the container; with Podman,
`--userns=keep-id:uid=1000,gid=1000` on a `podman run` makes that user you.

What a service's API holds becomes tables in such a folder with `connect/` ([spec.md](spec.md#what-a-service-holds)).

## Using it

What should be so is said once and then watched: an invoice is paid within 30 days, each part has an owner, what runs works
([spec.md](spec.md#what-should-be-so-and-is-not)). What may be done about it is an action, which a board turns on; an agent proposes and a person
says yes ([spec.md](spec.md#what-may-be-done-about-it)). When a sheet and a mail disagree, each board chooses how that is settled
([spec.md](spec.md#who-says-so-and-what-is-believed)).

Programs use the API (`lib/graphboard/web/api.ex` lists it), with the key as a bearer token:

    POST /api/add         {"board": "work", "nodes": [{"type": "Project", "key": "x", "name": "X"}], "edges": [], "documents": []}
    POST /api/recall      {"query": "what did we decide about X?"}
    POST /api/view        {"text": "what is X?"}
    POST /api/boards      {"board": "work", "visibility": "public"}
    GET  /api/changes     ?after=CURSOR&wait=25
    POST /api/steps       {"name": "mine", "runs": "http://127.0.0.1:9000", "wants": {"what": ["document"]}}

## Updating

    git pull && docker compose up -d --build

The files of `priv/sql` that the database has not had run when the server starts. There is no way back: an older server has not been tried on
a newer database.

## Inside an Elixir program

It is one child of a supervisor, with the same settings as options and no container of its own (`lib/graphboard.ex`):
`{Graphboard, url: fn -> ... end, key: fn -> ... end, port: 8120}`. A program that also runs an agent can put the chat with it beside the graph,
and what it has in mind on it as light ([spec.md](spec.md#the-page)).

## Tests

`./test.sh` runs them against a database of their own, in a container (`CONTAINER_ENGINE=docker` for Docker), and needs `pdftotext` (poppler-utils) and `unzip`. `./test.sh connect` tests the
connector, and `./test.sh cognee` the extractor in `graphboard_cognee/`, which needs [uv](https://docs.astral.sh/uv/).

`graphboard_cognee/` is what [Substrate](https://github.com/OpenReplicant/Substrate) runs in
[Cognee](https://github.com/topoteretes/cognee): an entity, and both ends of a relation, must appear word for word in the passage.

What Graphboard was before is at the tags `archive/boards-1`, `archive/app-1` and `archive/app-2`.

# Graphboard

A graph that people and programs share. Agents read it and write to it as their memory, people watch it on a live page, and whoever follows
is told what changed. It is for somebody who runs an agent, or several, and wants to see and correct what they know. It is Postgres,
with [pgvector](https://github.com/pgvector/pgvector) and [pgGraph](https://github.com/evokoa/pggraph), behind a small Elixir server.

![The page: an assistant on one side, and on the other the graph, with what it has in mind lit and what it has just added](docs/page.jpg)

*A picture with made-up data. The chat on the left stands for another program's ([Cascode](https://github.com/OpenReplicant/Cascode)). By itself Graphboard shows the graph.*

- **Things, links and documents**, kept in **boards** that are shared or kept apart. Each thing and link is of a kind that the ontology
  names.
- **Recall** by words, by the things a question names and, with an embedder, by likeness. **Every change, in order**, to whoever follows.
- **Agents** connect over MCP. **Programs** use a JSON API, and **steps** in any language are sent the changes and answer with what to add.
- **Access is kept by Postgres** (row security), so no interface can forget it.
- **No model is needed.** What is read in states its own links; known names are looked up.
- **Names and links from text**, if you turn it on: by the signs in the text, or with a model that may choose only from the board's own
  kinds. What it finds is provisional and tied to its passage ([how well](docs/spec.md#names-and-links-found-in-text)).

## Start

It needs Docker or Podman with Compose, and `git` and `curl`. The first start downloads and builds two images, which takes some minutes;
`up` returns when the server is ready.

    git clone https://github.com/OpenReplicant/Graphboard && cd Graphboard
    docker compose up -d --build --wait                          # or `podman compose`, here and below
    docker compose exec graphboard cat /secrets/owner; echo      # the key of `owner`, made at the first start

Open http://127.0.0.1:8120 and sign in with the name `owner` and that key. The page is empty. Load a made-up board, a bakery that takes
orders online:

    KEY=$(docker compose exec -T graphboard cat /secrets/owner)
    curl -H "authorization: Bearer $KEY" -H 'content-type: application/json' http://127.0.0.1:8120/api/add -d @example/board.json

Type `how are orders paid?` into the page. Another port is `GRAPHBOARD_HOST_PORT=8130 docker compose up -d --wait`, and then 8130 in the addresses here.
`docker compose down` stops it and keeps the data; `down -v` removes the data and the keys.

## Ontologies

Under your name, `Ontologies`: the sets of kinds in use, which of them each board keeps to, and a catalog of published ontologies
(PROV-O, ORG, schema.org, Dublin Core and others) and of repositories that hold many. An admin previews one, from the catalog, an https
address or a file, and takes the terms wanted. A vocabulary or a board can be saved as Turtle. [docs/spec.md](docs/spec.md) says what is
and is not taken.

## What fills it, and what it makes of it

A folder of papers is read as it is: PDF, Word, PowerPoint, text, Markdown, web pages, mails and mailboxes, spreadsheets, calendars and
contacts. So are descriptions with a structure of their own: data in RDF, Backstage catalog files, BPMN 2.0 processes and OpenAPI 3
descriptions. A service or a database is read through [`connect/`](docs/spec.md#what-a-service-holds).

Under your name, `Sources`: who and what writes to each board, the steps, and the sources that can be read from, each with its command.
Beside a thing that is open: what is expected of it, what was learned about it, and where sources disagree.

## Connect an agent

On the page, under your name, open `People and access`: add an agent, copy its key, which is shown once, and give it `write` on the board
`sample`. Put the key in the environment as `GRAPHBOARD_KEY`, and this in `.mcp.json` where you start Claude Code:

    {"mcpServers": {"graphboard": {"type": "http", "url": "http://127.0.0.1:8120/mcp",
                                   "headers": {"Authorization": "Bearer ${GRAPHBOARD_KEY}"}}}}

For recall with each request, and skills, there is a [plugin](docs/plugin.md), which any harness's agent can also fit to itself.
Then ask it how orders are paid. [docs/mcp.md](docs/mcp.md) has Qwen Code, the tools, and how an agent is woken when a board changes.

## What is young

This is the first release (0.1.0). Interfaces may still change.

- No image is published: the first start builds both.
- It listens on 127.0.0.1 only, over plain HTTP. To reach it from elsewhere, put a proxy with TLS in front.
- Recall by likeness needs a model server of your own.
- A service that needs a sign-in in a browser cannot be read yet, and no action sends anything.

## Read on

- [docs/run.md](docs/run.md): settings, reading in your own files, the API, updating, backup and restore, use inside an Elixir program, tests.
- [docs/spec.md](docs/spec.md): what each interface promises, and what is not planned.
- [docs/mcp.md](docs/mcp.md), [docs/steps.md](docs/steps.md): for agents, and for programs that react to changes.
- [CHANGELOG.md](CHANGELOG.md), [NOTICES.md](NOTICES.md). [catalog-info.yaml](catalog-info.yaml) is the map of the parts.

Apache-2.0 (`LICENSE`).

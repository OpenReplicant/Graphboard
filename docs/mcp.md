# The graph for an agent: MCP

`/mcp` offers the graph to any agent harness that speaks the [Model Context Protocol](https://modelcontextprotocol.io): as its memory, and
as a board that it shares with people and other agents. It is on the same port as the page and `/api`, with the same keys and the same access.

Give each agent a key of its own: under your name on the page (`/people`), add an agent, copy its key, and give it `read` or `write` on
boards. What it writes then has its name on it, and it is told of what others write but not of what it wrote itself.

## Claude Code

In `.mcp.json` of a project, with the key in the environment as `GRAPHBOARD_KEY`:

    {"mcpServers": {"graphboard": {"type": "http", "url": "http://127.0.0.1:8120/mcp",
                                   "headers": {"Authorization": "Bearer ${GRAPHBOARD_KEY}"}}}}

`claude mcp list` says whether it connects; a server from `.mcp.json` is approved once, when `claude` starts there. `@graphboard:` in a
message then offers the boards, to put one in the conversation. To have Claude woken when a board changes, start it with
`CLAUDE_CODE_EXPERIMENTAL_MCP_EVENTS=1 claude` and say "subscribe to board.changed on projects"
([what it needs](https://code.claude.com/docs/en/mcp#mcp-events)).

## Qwen Code

In `.qwen/settings.json` of a project, or `~/.qwen/settings.json`:

    {"mcpServers": {"graphboard": {"httpUrl": "http://127.0.0.1:8120/mcp", "versionNegotiation": "auto",
                                   "headers": {"Authorization": "Bearer $GRAPHBOARD_KEY"}}},
     "experimental": {"mcpEvents": true}}

In a project, `qwen mcp approve graphboard` lets it in. The last line is for being woken when a board changes, which also needs `auto`.

## What it offers

| Tool | For | |
| --- | --- | --- |
| `recall` | passages that answer a question, and the ids of the things that it names | reads |
| `about` | what is known of a thing, by name, id or `kind/key`; with `hops`, what is linked to it, with ids | reads |
| `remember` | things, links and documents, added in one call or not at all | writes |
| `forget` | things and documents, removed for everybody | destroys |
| `changes` | what others wrote since a cursor, or a time | reads |
| `act` | something that may be done about a thing, which `about` tells ([spec.md](spec.md#what-may-be-done-about-it)); an agent's waits for the yes of a person. Offered to those who may read a board that has turned an action on | proposes, or writes |

- **Resources**: `graphboard://board/NAME`, `graphboard://thing/ID` and `graphboard://kinds` (what each kind of thing and link means).
- **The kinds** are named in the description of `remember`; what they mean is in the resource, and in the error when one is wrong. Kinds of
  published ontologies are told only where a board that the agent may read can use them, at most 40 of a list by name
  ([spec.md](spec.md#published-ontologies)).
- **An event**, `board.changed` (`board`, and `mine` for what was written with one's own key too): one for each time that something was
  written, with the first 20 changes in words. It carries a cursor, so what came while an agent was away is had afterwards.

A whole board, access, people and graph queries are not offered to agents; those are on the page and in `/api`.

## Skills

Two [Agent Skills](https://agentskills.io) say how to use the tools well. Copy the folders to where your harness looks for skills; for Claude Code that is
`.claude/skills/` of a project, or `~/.claude/skills/`.

- [`use-as-memory`](../skills/use-as-memory/SKILL.md): look first, write what a later session will need, correct what was wrong.
- [`build-knowledge`](../skills/build-knowledge/SKILL.md): read material thoroughly into a board, with ontologies that fit and the source of everything, until the
  graph answers its questions.

## The protocol

- Two revisions are spoken: [2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28), in which every request stands alone,
  and the handshake of 2025-11-25 and 2025-06-18, which many clients still begin with. The older ones get the tools and resources, but
  no word of changes; they ask with `changes`.
- Changes are told in two ways. The [Events extension](https://modelcontextprotocol.io/extensions/events/overview), by `events/stream` or
  `events/poll`, is what Claude Code and Qwen Code can hand to the model; it is a beta and may still change. `subscriptions/listen` tells
  a program that a resource is out of date, and no more.
- A stream says something at least every 15 seconds. It ends when its key or its access to the board does, with the next thing it says.
- A wrong key gets 401. A browser's session is no key here. A page of another site, or of another port, gets 403 (`Origin`); programs send
  no origin. There is no OAuth, so a hosted client that can only sign in that way cannot connect.
- It is written on Plug, in `lib/graphboard/web/mcp.ex`, with no library.

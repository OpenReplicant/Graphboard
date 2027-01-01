# Changelog

## 0.1.0 (not yet released)

The first tagged release.

- The graph on Postgres 17 with pgvector and pgGraph: boards, things, links and documents, kept apart by row security.
- Recall by words, names and, with an embedder, likeness, each with a weight that can be asked for, and the first places read once more by a small model (`GRAPHBOARD_GRADER_URL`; off by
  default); neighbours, views, GQL queries, and every change in order.
- A thing that is open can be laid out with what it is linked to: in lanes by kind of link, as a web, or in rings. Drawn by G6 5.1.1.
- One page and `GET /api/modules` say what this Graphboard is made of; `docs/modules.md` says how to add a part, and which can be another program.
- Policies: when a change is as described, and the graph around it is too, a message goes to a program or onto the board. A change now says
  what was there before (`was`).
- Who waits for changes is told of a board that was made meanwhile; it came only when the wait was over, up to 25 seconds.
- Links say what they are: named along the line, with an arrow, in the graph and laid out; what a kind means and its ontology by the
  pointer, and its entry on `Ontologies` a click away. Kinds of links can be hidden.
- When something was so (`valid_from`, `valid_to`), of statements and of links, apart from when it was said and when it was known here: ask what was so on a
  day, or for the history. What is told of a time to come is so once that has come.
- Every vector says which model made it, and only those of one model are compared. Several models can be there at once, and things have vectors as passages have, of text, sound,
  pictures or video (`POST /embeddings`, `POST /alike`). Those there were are taken to be of `qwen3-embedding-0.6b`: with another model, start the step `embed` again.
- A value that was stated or observed may have 2,000 characters (it was 200): a note on somebody is longer than a state.
- A research graph (source `research`): papers, what they claim, the goals that would serve, and what came of trying it.
- What words can mean (source `wordnet`): the meanings of Open English WordNet, all or by subject, with what each is a kind of and a part of. A text does not
  name them by itself; `/api/named` gives them for `kinds: ["LexicalConcept"]`.
- A plugin for agent harnesses (`plugin/`), after the open standard Agent Plugins 1.1: the MCP server, recall with each request, and two skills, `use-as-memory` and `build-knowledge`.
  `plugin/SETUP.md` says what an agent has to bring about in a harness that has no plugins.
- Agents can search the ontologies: the MCP tool `ontologies`.
- A list of what is to be done: `Todo`, with actions that a board turns on, so that an agent proposes and a person says yes.
- The connector reads JSON with simplejson: every orjson up to 3.13.0, the newest, can write past its buffer. It sets that itself, in the image or
  out of it. A scanner still names orjson, since dlt 1.33.0 requires it to be installed.
- The connector asks the address of `base_url` alone, also without a key: a redirect or a next page to another is not followed.
- A new release of an Elixir package is taken when it is a week old, or after the wait in `HEX_COOLDOWN`.
- The live page, sign-in, and `/people` for access and keys; a chat of another program can be beside the graph.
- MCP for agents, with an event when a board changes.
- Steps, sources, and a connector for services with dlt. The sources: git, decisions, an agent's ledger, SysML, data in RDF, Backstage
  catalog files, BPMN 2.0 processes, OpenAPI 3 descriptions, and a folder of papers, which may hold PDF, Word, PowerPoint, text, Markdown,
  web pages, mails, mailboxes, spreadsheets, calendars and contacts. New dependency: yaml_elixir (with yamerl).
- `connect/` can sign in (bearer, API key, basic, OAuth2 client credentials; the key from a file or the environment, sent to that
  address only) and ask only for what is new. It reads PostgreSQL and SQLite too, and has ready settings for GitHub, GitLab, Jira and Notion.
- The step `wikipedia` looks up what a question on a board asks for: the definition with its source, passages of the article, links to other ideas, and where there are pictures. Off
  until `GRAPHBOARD_WIKIPEDIA` is set; only a subject's name goes out, and never somebody's.
- The step `extract` finds new names in texts and, if asked for, the links that a text states (`GRAPHBOARD_EXTRACT=names` or `links`; off
  by default). It works with a model or without, bounded by passage and by day; a board's passages go to a model only if its
  `visibility` allows it. On 21 labelled passages 0.93 of the things and 0.76 of the links were right. New kind of link: `is_like`.
- A page of sources (`/sources`): what writes to each board, the steps (on, off, start again), and the sources there are with their
  commands. Beside a thing: what is expected of it, what was learned (with a yes or a no for a learned link), and where sources disagree.
- A link can be retired (`add` with `status: retired`), and `learn` does not add it again.
- Published ontologies taken as vocabularies, term by term, from a catalog (`priv/ontologies.json`), an https address or a file (Turtle,
  RDF/XML), on the page `/ontologies` and over the API; a vocabulary or a board as Turtle. New dependency: saxy.
- A kind that came with Graphboard and only roughly fits its published term says so (`match`: `broadMatch`, `closeMatch`), in the
  database and in Turtle; `changes` is now near `prov:generated`. Agents over MCP are told the kinds of ontologies that their boards can
  use. Turtle with descriptions under a share-alike licence says so, and so does the page.
- A backup and its restore, with `pg_dump` and `pg_restore` (`docs/run.md`).
- What is expected and late, actions that wait for a person's yes, who says what and what is believed, what is known of a person,
  and for whom each board is (`visibility`).
- `compose.yaml` starts the database and the server in one command, with passwords made at the first start, and `example/board.json` is a
  made-up board to load.
- A proxy that knows who is there may send their key with a page, which signs them in.

A database made by an earlier commit is brought up to date when the server starts. This was tried from commit `0ba2622`.

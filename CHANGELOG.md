# Changelog

## 0.1.0 (not yet released)

The first tagged release.

- The graph on Postgres 17 with pgvector and pgGraph: boards, things, links and documents, kept apart by row security.
- Recall by words, names and, with an embedder, likeness; neighbours, views, GQL queries, and every change in order.
- The live page, sign-in, and `/people` for access and keys; a chat of another program can be beside the graph.
- MCP for agents, with an event when a board changes.
- Steps, sources (git, decisions, an agent's ledger, SysML, folders of papers, mails and spreadsheets), a connector for services with dlt.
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

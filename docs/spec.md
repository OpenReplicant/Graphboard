# Graphboard: what is being built

Pete's words, 2026-12-22: "a proper clone/replacement in Elixir with a Postgres backing"; "make our UI snazzy"; "feature parity with
the core very quickly as interfaces to Postgres (with user permissions)"; "everything being ingested into the same
graph(blackboard) and an LLM agent's context could be serialized from a query result (or template filled by several) whilst at the
same time algorithms could run over the same data, and we can build our own triggers on top of a change stream"; "building the
graph WITHOUT an LLM"; "cognee's 'dataset' is graphboard's 'board'".

**The goal: one graph that programs and people write to and read from at once, and that says what changed.** It takes over from
Cognee in Substrate when it recalls at least as well on the same questions. Until then Cognee stays as it is.

The map of the parts is [../catalog-info.yaml](../catalog-info.yaml) (for Morphogen). This page says what each promises.

## Words

| Word | Is | Cognee's |
| --- | --- | --- |
| board | what is shared or kept apart: things, links, documents | dataset |
| thing, link | a node and an edge, each of a kind that the ontology names, `confirmed` or `provisional`; or `retired`: kept, but in no view, picture, recall by name or neighbourhood | node, edge |
| document, passage | what somebody wrote, and a piece of it | data, chunk |
| term | a kind of thing or link; for a link, how much attention it passes on | ontology |
| principal | a person, an agent or a role | user, agent, role |
| session | one browser that somebody signed in with, for 30 days | login |
| view | a question to the graph and the form its answer is written in, for a model's context | search type |
| change | one thing, link or document added, changed or removed | none |

## What each interface promises

| Interface | Promises | Checked by |
| --- | --- | --- |
| `add` | things, links and documents in one call, all or nothing; the same call again changes nothing | tests |
| `forget` | things and documents are gone, with their links and words, also from the change log, which keeps only that something of that kind was there, and who removed it when | tests |
| `recall` | the passages that fit a question best: by words, by likeness when there is an embedder, by the things it names | tests; the look-up questions, against Cognee |
| `neighbours` | what is linked to these things, a few links out | tests |
| `view` | text for a model, with where each line is from | tests |
| `changes` | every change, in order, none missed, from any place in the stream | tests, with transactions that overlap |
| `gql` | graph queries (pgGraph), as the one who asks | tests |
| `access` | nobody reads or writes past their access, whatever the interface | tests on every interface |
| `sign-in` | a name with its key or password opens a session, and nothing else does; a session that ends closes its pages at once | tests |
| `page` | a person sees the graph, finds things in it and watches it change | tests; a look at it |
| `people` | a person sets their password, ends their sessions and shares their boards; an admin adds and removes others | tests; a look at it |

Access is kept in Postgres (row security), so no interface can forget it.

## Who gets in

- **The server** signs in to Postgres as `graphboard_server`. By itself it can read the change log (which has names and properties,
  but no passages), make pgGraph's index and call the sign-in functions. For all else it becomes `graphboard_app` for one principal and one
  transaction. The superuser in `GRAPHBOARD_DATABASE_URL` is used only at the start. This guards against a mistake in a query. It does not
  guard against somebody who has taken over the server, who can name any principal.
- **A program** gives its key to `/api` as a bearer token.
- **A person** signs in on the page. The functions in `priv/sql/004_sign_in.sql` do it, for any program with that login: `sign_in`,
  `signed_in`, `sign_out`, `set_password`. Passwords are kept as bcrypt, and of a session's token only the hash.
- After five wrong passwords for a name in fifteen minutes its password waits; its key still works, so nobody can shut somebody else out.
  A name that nobody has is treated the same and takes as long.
- A new password ends that person's other sessions. A new key ends all of them, and the password with them. A session lasts 30 days, also
  over a restart of the server.
- One principal has at most 4 requests in the database at once, each for at most 15 seconds, and 50 that wait for changes; more are told 429.
  The server's own reading, and signing in, do not wait behind them.
- What crashes leaves in the log where it was and the kind of error, never the values (`Graphboard.Reports`).
- The cookie is sent only by pages of the same site (`SameSite=Strict`), and what writes must come from this very page: another port of the
  same machine is the same site to a browser. Such a port may show the page in a frame if it is on 127.0.0.1.

## Building the graph, cheapest first

1. What is stated by structure: git, decisions, pull requests, an agent's ledger. No model.
2. Names that are known.
3. New names: a parser proposes, a small model says what kind.
4. The decision model, for what is doubtful; the ontology gives the answers it may choose from.
5. A language model, for what is left.

Each step is an operator (Cascode's), so it is logged, checked in use and replaced by something cheaper when that has proved right.

## Milestones

| | What | Done when |
| --- | --- | --- |
| 1 | The store, access, `add`, `recall` by words and names, `neighbours`, `view`, `changes`, `gql`; sources 1 and 2; the page | the tests pass; Pete's decisions and pull requests are in it and on the page |
| 2 | The picture of now in Cascode, over `changes` and `neighbours` | a message lights up what it is about |
| 3 | Embeddings; new names and links from text (3 and 4); links measured, not only things | measured on labelled text |
| 4 | Instead of Cognee | at least as many look-up questions right, in the same conditions |

**Not planned until somebody needs it:** connectors (Google Drive, Slack, Linear), tenants, a cloud, other databases.

## Measured so far (2026-12-22)

- 1,201 things and 3,730 links from the five repositories, Substrate's decisions and the assistant's ledger, with no model, in 17 s.
- Recall on 28 look-up questions over the projects' files (752 files): a passage that answers is among the first ten for 21, and is
  the first for 11, by words and names alone. These are the practice questions; Cognee has not been asked them in the same conditions.
- The server's image is 45 MB, and it takes about 100 MB of memory with an empty graph.

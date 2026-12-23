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
| thing, link | a node and an edge, each of a kind that the ontology names, `confirmed` or `provisional` | node, edge |
| document, passage | what somebody wrote, and a piece of it | data, chunk |
| term | a kind of thing or link; for a link, how much attention it passes on | ontology |
| principal | a person, an agent or a role | user, agent, role |
| session | one browser that somebody signed in with, for 30 days | login |
| view | a question to the graph and the form its answer is written in, for a model's context | search type |
| change | one thing, link or document added, changed or removed | none |
| step | a program that is given the changes it wants, and answers with what to add | task; there is no pipeline, since a step's additions are changes that the next may want |
| source | a reader of something outside that states its own things and links | loader |

## What each interface promises

| Interface | Promises | Checked by |
| --- | --- | --- |
| `add` | things, links and documents in one call, all or nothing; the same call again changes nothing | tests |
| `forget` | things and documents are gone, with their links and words | tests |
| `recall` | the passages that fit a question best: by words, by likeness when there is an embedder, by the things it names; each with its document and where it stands in it (`place`: a page, or the headings above it) | tests; the look-up questions, against Cognee |
| `neighbours` | what is linked to these things, a few links out | tests |
| `view` | text for a model, with where each line is from | tests |
| `changes` | every change, in order, none missed, from any place in the stream | tests, with transactions that overlap |
| `steps` | each is given every change it wants, in order within a board, again until it has handled it, and never its own; it sees and writes what its own principal may; what it adds is `provisional` | tests, with a server that fails and a runner that is killed |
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
- The cookie is sent only by pages of the same site (`SameSite=Strict`), and what writes must come from this very page: another port of the
  same machine is the same site to a browser. Such a port may show the page in a frame if it is on 127.0.0.1.

## Building the graph, cheapest first

1. What is stated by structure: git, decisions, pull requests, an agent's ledger. No model.
2. Names that are known.
3. New names: a parser proposes, a small model says what kind.
4. The decision model, for what is doubtful; the ontology gives the answers it may choose from.
5. A language model, for what is left.

1 is a source (`lib/graphboard/source/`), 2 is part of `add`, and what follows are steps ([steps.md](steps.md)). Each is an operator (Cascode's), so it is logged, checked in use and replaced by something cheaper when that has proved right.

## A folder of papers

`bin/graphboard-load URL folder DIR NAME` reads PDF, Word (.docx), plain text and Markdown below `DIR` (`lib/graphboard/source/folder.ex`). No model.

- Each file is a `Paper`, part of its `Folder`. Its key is `NAME/` and where it lies, so two folders on one board need two names.
- **Again** changes nothing if no file changed. A file that changed is taken in again; one that is gone is forgotten, with its links and words. One
  that was moved or renamed is, to the graph, gone in one place and new in another. A folder that is empty or not there changes nothing.
- **Not read, and why**: scanned, locked, broken, a link, larger than 100 MB, more than 3 MB of text, or a kind that is not read. The load prints each, and
  the paper is in the graph with the reason in `read`, in words that a question finds. A PDF with some pages that have no text says which.
- **What a file says of itself** is often a template's. A title and a date are taken only where the paper's own text or name says the same, a
  person or an organisation as its author only where the text names them, and then `provisional`. A paper that names another by its file's name is linked to
  it (`mentions`, `provisional`). Numbers such as "PPN 02/18" are not followed: each office writes them in its own way.
- **Lost**: pictures and what is written in them; a PDF's tables come cell by cell, not always along the row; in Word files the numbers that Word itself
  gives to clauses, comments, and the heads and feet of pages.

Strangers write papers, so what reads them is kept apart. `pdftotext`, `pdfinfo` and `unzip` each run as a process of their own, on a copy named `in` in
an empty directory, with 60 s, 1 GB of memory, 50 MB to write and none of the server's environment; no shell sees a file's name. They have no
network where the system lets an ordinary user take it away: in the image under Podman it does, on Ubuntu itself it does not, and the load says so. The XML in a Word
file is read here, by Erlang's parser, which fetches nothing and refuses entities. Links are not followed. This does not guard the files
of the user who loads against a fault in `pdftotext` that lets a paper run code: load strangers' papers through the image, which sees only their folder.

## Likeness

The step `embed` gives each passage a vector, one at a time, on the boards where it may write. A recall asks the embedder for the question's vector and
waits 1 s at most; without it, words and names answer alone. The 60 nearest passages are a third ranking beside those two, joined by reciprocal rank.
Whoever may read fewer than 5,000 passages has each of them compared. Above that the index (HNSW) is used, which holds everyone's passages
and drops afterwards what may not be read; it goes on looking until it has 60, but one that lies far from all others may be missed.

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
- 117 public office papers (58 PDF, 59 Word, 35 MB): 110 read, 4 in part, 3 scanned and not read, in 5 s; 46 s with writing them to the graph, and 5 s
  to find that nothing changed. On 30 questions put in other words than the papers', a passage that answers is among the first ten for 16 by words and names, and for
  24 with likeness; it is the first for 7 and 13. All 30 answers are in a passage, so the rest is ranking.
- The server's image is 67 MB, of which 21 are for reading PDF, and it takes about 100 MB of memory with an empty graph.

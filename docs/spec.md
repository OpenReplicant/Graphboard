# Graphboard: what each part promises

**The goal: one graph that programs and people write to and read from at once, and that says what changed.** It took over
from Cognee as the memory of Substrate once it recalled better on the same questions ("Measured", below).

The map of the parts is [../catalog-info.yaml](../catalog-info.yaml) (for Morphogen). This page says what each promises.

## Words

| Word | Is | Cognee's |
| --- | --- | --- |
| board | what is shared or kept apart: things, links, documents | dataset |
| thing, link | a node and an edge, each of a kind that the ontology names, `confirmed` or `provisional`; or `retired`: kept, but in no view, picture, recall by name or neighbourhood | node, edge |
| document, passage | what somebody wrote, and a piece of it | data, chunk |
| term | a kind of thing or link; for a link, what it may join, whether it is transitive, and how much attention it passes on | ontology |
| vocabulary | the terms that belong together, such as `systems`; a board may keep to some | none |
| label | a word for a thing: its name, its key, or another that people use | none |
| principal | a person, an agent or a role | user, agent, role |
| session | one browser that somebody signed in with, for 30 days | login |
| observation | a thing's property and its value from a moment on, seen or brought about by somebody (`acted`) | none |
| rule | what follows from a value, over which links, within how many seconds | none |
| prediction | a rule used once, for one thing: how likely it was thought to be, and whether it held | none |
| view | a question to the graph and the form its answer is written in, for a model's context | search type |
| change | one thing, link or document added, changed or removed | none |
| step | a program that is given the changes it wants, and answers with what to add | task; there is no pipeline, since a step's additions are changes that the next may want |
| source | a reader of something outside that states its own things and links | loader |

## What each interface promises

| Interface | Promises | Checked by |
| --- | --- | --- |
| `add` | things, links and documents in one call, all or nothing; the same call again changes nothing | tests |
| `forget` | things, links and documents are gone, with their links and words, also from the change log, which keeps only that something of that kind was there, and who removed it when | tests |
| `recall` | the passages that fit a question best: by words, by likeness when there is an embedder, by the things it names; each with its document and where it stands in it (`place`: a page, or the headings above it); no more of one document than `per_document`, when given | tests; the look-up questions and the conversation questions, against Cognee |
| `neighbours` | what is linked to these things, a few links out; or along chosen links only, one way, to the end | tests |
| `vocabularies` | a link joins only what its term allows, and a board that keeps to some vocabularies gets nothing of another | tests |
| `ontologies` | a published ontology is taken only as far as an admin chooses, into the same vocabularies, and never over a kind that is there; only public https addresses are fetched; what is written as Turtle is what the caller may read | tests; the catalog was read from its sources on 2026-12-25 |
| `actions` | what a board has turned on is done by who may, or waits for the yes of a person; all or nothing, and each with who and when | tests, with several who say yes at once |
| `world` | what follows from a value is predicted when it is seen, and counted as held or not only when somebody looked; a link is learned only as `provisional`, never again once a person took it back | tests; a trial on copies of a real stack |
| `view` | text for a model, with where each line is from | tests |
| `changes` | every change, in order, none missed, from any place in the stream | tests, with transactions that overlap |
| `steps` | each is given every change it wants, in order within a board, again until it has handled it, and never its own; it sees and writes what its own principal may; what it adds is `provisional` | tests, with a server that fails and a runner that is killed |
| `policies` | a message for each change that is as it says and has around it what it says, none for what happened before it was made; the same one again has the same `id`; it reads what its own principal may | tests |
| `extract` | what is found in a text is `provisional`, is in the text, and is of a kind that the board has; it goes when no passage says it any more; only what the board allows goes to a model, and no more than a day may take | tests, with a model that fails, and one that does as the text tells it; precision and recall on labelled passages |
| `wikipedia` | only the name of a subject goes out, and never one that a person has whom the step may read of; what is found is `provisional`, with the version of the article it is from; a question that has an answer is not asked again; what cannot be told apart stays open | tests, with a small encyclopedia of their own; how often the right article is found |
| `gql` | graph queries (pgGraph), as the one who asks | tests |
| `modules` | everything this Graphboard is made of, as the one who asks may see it; no address and no key is told ([modules.md](modules.md)) | tests |
| `access` | nobody reads or writes past their access, whatever the interface | tests on every interface |
| `sign-in` | a name with its key or password opens a session, and nothing else does; a session that ends closes its pages at once | tests |
| `mcp` | an agent has the graph as its memory, and is told when a board changes ([mcp.md](mcp.md)) | tests; the official Inspector and SDKs |
| `glow` | what an agent has in mind is light on the page of whoever it is told for, and only on what they may see | tests |
| `page` | a person sees the graph, finds things in it, watches it change, and plays it from its start | tests; a look at it |
| `companion` | a page of another program is beside the graph, for whom the host says; when it fails the graph goes on | tests; a look at it |
| `people` | a person sets their password, ends their sessions and shares their boards; an admin adds and removes others | tests; a look at it |

Access is kept in Postgres (row security), so no interface can forget it.

## Who gets in

- **The server** signs in to Postgres as `graphboard_server`. By itself it can read the change log (which has names and properties,
  but no passages), make pgGraph's index and call the sign-in functions. For all else it becomes `graphboard_app` for one principal and one
  transaction. The superuser in `GRAPHBOARD_DATABASE_URL` is used only at the start. This guards against a mistake in a query. It does not
  guard against somebody who has taken over the server, who can name any principal. In another program's node (`Graphboard` as a child) that
  is everything else in the node.
- **A program** gives its key to `/api` as a bearer token, and **an agent** to `/mcp`. A stream that stays open ends with its key.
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

## The page

- **Two lights.** Amber is an agent's, ice (a light blue) a person's, wherever they are: in the light on a thing, the ring round what was
  changed, the lines that say what changed, and the slider. An agent's is also a diamond and a dashed ring, a person's a dot and a whole one.
- **What glows** is what an agent has in mind, told by whoever runs it: `Graphboard.Glow.tell(person_id, [{thing_id, 0.8}])`, the whole
  list each time. That a thing is active says that somebody spoke of it, so it is told for somebody by name, or for `:all`. The strength of the light is the
  number. When a question is typed, the page works out by itself what that lights, and shows it instead; a line says which of the two it is.
- **What changed** comes in words ("assistant linked S-340 to Cascode"), and the names in it open the things. The list, and the canvas with
  it, can be kept to what changed from now on, or in the last ten minutes, hour or day.
- **From the start:** the slider plays the change log, as far as this person may see it, over the things where they are now. Its steps are the
  changes, not the time between them. The page draws the 3,000 things with the most links. What was removed is not shown again.
- **A companion** is a LiveView of another program in a panel beside the graph. The program that runs both gives it with one setting,
  `{Graphboard, companion: &MyHost.companion/1, ...}` (`lib/graphboard/web/companion.ex`): it is told who looks, and gives the page or `nil`.
  Neither program knows the other. A conversation is private, so the host says for each person whether there is one.
- **The camera** goes to what is lit and to what an agent changes, until somebody moves the canvas by hand; "Follow" lets it lead again.
- By keyboard: `/` to ask, Escape to close or clear, arrows and `+` `-` `0` on the canvas, arrows on the edge between the two panels.
  Nothing moves by itself for whoever asks their system for less motion.
- **Beside a thing** that is open, each closed until asked for, and not there when there is nothing:
  - *Expected*: each expectation of it, and how the thing stands (`met`, `waiting`, `late`, `missing` ...).
  - *Learned*: links that `learn` added and that wait for a person, with a yes for who may write to their board; links that never held;
    and how often the rules that concern the thing held, over its whole board (`score`).
  - *Sources disagree*: what each says, how far each is believed and trusted, and how the board settles it. When it is not settled,
    the `Question` is one step away.
- **No to a link**: beside *Yes* there is *No* for a link that waits, and a link whose promise never came can be retired. Both take `write`
  on its board. A retired link is kept but shown nowhere, and `learn` does not add it again. **To undo it**, state the link again as
  confirmed, which is also what a source that states it does:
  `POST /api/add {"board": "work", "edges": [{"source": ["Component", "mailer"], "relation": "depends_on", "target": ["Component", "orders"], "status": "confirmed"}]}`.
- **`add` of a link** with `"status": "retired"` retires one that is there, and keeps its properties; one that is not there is not made. Said
  again as `confirmed` (or with no status) it is back; as `provisional`, as a step's additions are and what `learn` finds, it stays retired.
- **What fills the graph** is on `/sources`: for each board that the reader may read, who has made changes and from what (the `origin` of its
  things and links), each with a count and the last time. An admin sees the steps too, turns them on and off and starts them again.
- **The sources there are** (`git`, `folder` and so on) are listed there with their commands. The list is `Graphboard.Load.sources/0`; each
  source says what it reads (`about`) and what follows its name (`args`), so a new one shows up by itself.

## Building the graph, cheapest first

1. What is stated by structure: git, decisions, pull requests, an agent's ledger. No model.
2. Names that are known.
3. New names: the signs in the text propose, a small model says what kind.
4. What is doubtful is decided by a model; the ontology gives the answers it may choose from.
5. Links between things, by a language model, and each asked about once more.

1 is a source (`lib/graphboard/source/`), 2 is part of `add`, and 3 to 5 are one step, `extract` ([below](#names-and-links-found-in-text), [steps.md](steps.md)), which asks whatever
model it is given: a decision model of its own for 4 has not been tried. Each is an operator (Cascode's), so it is logged, checked in use and replaced by something cheaper when that has proved right.

## The ontology

Which kinds there are depends on what is described, so they come in vocabularies (`priv/sql/014_concepts.sql`, `lib/graphboard/vocabulary.ex`), each
after a published one: `common`, `concepts` (SKOS), `work` (DOAP), `papers` (Dublin Core), `systems` (a small part of SysML v2),
`catalog` (Backstage), `bpmn` (BPMN 2.0), `openapi` (OpenAPI 3), `research` (schema.org). A term's `iri` is the
published term, where there is one. Where that term is only near the kind, `match` says how, in SKOS's words: `broadMatch` (the term is
wider, as `prov:Entity` is than `Decision`) or `closeMatch` (`priv/sql/026_iri_match.sql`). Without a `match`, the kind is that term.

- **A board selects.** `POST /api/keep` names the vocabularies of a board, beside `common` and `concepts`; without it, a board may use all.
- **A question selects.** `neighbours` follows the links it is given, or those of a vocabulary, `out`, `in` or both ways. If all of them are
  transitive it goes on to the end. What stops when X stops: `{"ids": [X], "links": ["depends_on", "part_of"], "way": "in"}`.
- **What makes no sense is refused**, and the answer says what would. A `parent` is a wider kind: where the wider one may go, the narrower may.
- **An admin adds** a vocabulary with `POST /api/vocabularies`.

**Concepts** are things of the kind `Concept`, so they have what every thing has: a board and its access, `provisional` until somebody
confirms them, a place in the change log. The words for one are its name and its `labels` (a property that any thing may have), and by any of
them it is found in a text. A thing `is_a` concept; a concept is `broader`, `related`, or the same as one in another vocabulary (`exact_match`,
`close_match`, `broad_match`). What a match rests on goes in its `props`, named as in SSSOM (`mapping_justification`, `confidence`).

Not there yet: concepts that are learned from what nothing fits.

### Published ontologies

`lib/graphboard/ontology.ex`, the page `/ontologies`, and `/api/ontologies`. An ontology is taken as a vocabulary: a class becomes a kind
of thing, an object property a kind of link, `rdfs:domain` and `rdfs:range` (or schema.org's `domainIncludes`, `rangeIncludes`) its
pairs, `rdfs:subClassOf` its `parent`, each with its IRI. What a board may do with them is what it may do with any vocabulary.

- **The catalog** (`priv/ontologies.json`) has standard ontologies, each with its address, licence, version and publisher as found at its
  source on the day it names, and repositories that hold many. LOV and the EBI Ontology Lookup Service can be searched from the page; the
  others are links.
- **Read, preview, take.** An admin reads one from the catalog, from an address, or gives the file, sees what each term would be, and
  takes what is wanted. The wider kinds that a term needs come along, and for a link the kinds it joins, when none of them was chosen.
- **A name is used once.** A term whose name another kind has gets the vocabulary's name in front (`prov_Person`), or a name the admin
  gives. A term whose IRI a kind has already is that kind, if the kind has no `match` and their names agree or it came from an ontology.
  Else it is said (`Decision` has the IRI of `prov:Entity`, which is wider), and it is that kind only when the admin gives it that name.
  Nothing that is there is changed by taking.
- **What is kept:** the ontology's IRI, version, licence and address, a hash of the file and the time.
- **A newer version** shows what it changes of what was taken before anything is written. Taking it brings those terms up to date; what the
  file no longer has stays.
- **Taking out** is only for what nothing uses: no thing or link, no board that keeps to it, no action, expectation or other vocabulary.
  What came with Graphboard stays.
- **Turtle:** `GET /api/vocabularies/NAME/turtle` and `/api/boards/NAME/turtle`. A kind is written as the published term that it is; one
  that is only near its term, or has none, is `urn:graphboard:term:NAME`, with its `skos:broadMatch` or `skos:closeMatch`. Where a
  vocabulary's descriptions are under a share-alike licence (schema.org: CC BY-SA), the file says so, and so does the page. Of a board: its things and its confirmed links; not its
  documents. A link's pairs become one domain and one range, each a union.
- **Fetching:** only https on port 443, only when everything the name resolves to is a public address, again after each redirect, and to the
  address that was looked at. To 20 MB, 30 s, 5 redirects, 300,000 triples. No proxy of the environment is used, so behind one give the file.
  Nothing that a file imports or names is fetched, and XML's DTD is skipped.
- **What is read:** Turtle and RDF/XML, not JSON-LD. Turtle is read by our own `lib/graphboard/rdf.ex`, not by RDF.ex, which makes an atom
  of every prefix: atoms are never freed, so files from outside could bring the server down.
- **What is not taken:** properties whose values are texts, numbers or days (a thing has those without a kind), a second wider kind, one
  link's narrower-than another, restrictions, and concepts of a SKOS scheme.
- **For agents** (MCP) a kind of an ontology is told only where a board that they may read can use it: its vocabulary is one that the board
  keeps to, or the board keeps to none. The description of `remember`, and the answer to a wrong kind, name at most 40 of them for things
  and 40 for links, since an agent pays for that list in every conversation; the resource `graphboard://kinds` has them all, with their
  meanings in the publisher's words.

## A system's model

`bin/graphboard-load URL sysml model.json` reads a model in SysML v2 (`lib/graphboard/source/sysml.ex`): parts, choices and their options, flows,
what depends on what, requirements and what verifies them. OpenSysML checks the model and writes the JSON. A model that is read again takes back
what it no longer says, and leaves what others have added.

## Data in RDF

`bin/graphboard-load URL rdf data.ttl` reads data, not a vocabulary (`lib/graphboard/source/rdf.ex`): Turtle, RDF/XML or JSON-LD, into the board
`data`. An individual becomes a thing of the kind that has its `rdf:type` as `iri`, a statement between two such things a link of the kind that
has its predicate, and the other values of a thing its properties; its name is its `rdfs:label`, `skos:prefLabel`, title or name.

- **Nothing is guessed.** Only kinds that the board's vocabularies have; a link only between kinds it may join. A kind that came with Graphboard
  is meant by its IRI only when the names agree, since that IRI may be wider (`Decision` has that of `prov:Entity`). What is left out is counted
  and named. A kind for it can be taken from its ontology first (above).
- **A thing's key is its IRI.** (The kinds of `catalog`, `bpmn` and `openapi` are meant by their IRIs as those of ontologies are.) A blank node is known by what it says; one that says only its type is left out.
- **What a board gives as Turtle comes back** with its kinds, keys, names, labels, properties, status and links. Not its documents, its
  provisional links or properties that are lists, which are not written.
- **JSON-LD** only as far as it can be read without fetching: expanded form, or with the `@context` in the file. A context at an address,
  `@import`, `@reverse`, `@nest`, `@included`, scoped contexts and containers other than lists and sets are refused.
- **Read again** under the same name (the file's, or a second word after the file), it takes back what it no longer says. Only what it brought
  in itself: a thing that was on the board before stays. A property that is gone from the file stays on the thing.
- At most 20 MB, 300,000 triples and 100,000 things. An XML DTD is skipped; only entities that the file declares as plain text are put in.

## A system's catalog

`bin/graphboard-load URL catalog DIR/catalog-info.yaml` reads a system as Backstage's entity files describe it
(`lib/graphboard/source/catalog.ex`), into the board `systems`: Component, API, Resource, System, Domain, Group and User, kinds of the
vocabularies `catalog` and `systems`. Their relations become `depends_on`, `part_of`, `owned_by`, `provides_api`, `consumes_api` and
`member_of`; who consumes an API of another component `depends_on` it too.

- **A thing's key is its name** (`namespace/name` outside `default`), its name the title, its properties `about`, `type`, `lifecycle` and
  `tags`. These are the kinds and keys of a map that Morphogen keeps, so what was put on a board from one is the same thing here.
- **A `Location`** is followed to files below the first file's directory, at most 200; an address is not fetched, a link not followed.
- **YAML** is read by [yaml_elixir](https://hex.pm/packages/yaml_elixir), so the files need no other program first. It is read in a
  process of its own, to 30 s and 1 GB; a file is at most 5 MB, and its aliases may not expand to more than 500,000 values. An alias inside
  `[ ]` or `{ }` is refused, since the parser under it reads that wrongly.
- **Read again** under the same name (a second word after the file; else the name of its first System), it takes back what it no longer
  says, and leaves what was on the board before. A board that keeps to vocabularies needs `catalog` and `systems`.
- **Left out**, and said: other kinds, and ends of links that the files do not describe and the board does not have.

## A process

`bin/graphboard-load URL bpmn process.bpmn` reads a process in BPMN 2.0 XML (`lib/graphboard/source/bpmn.ex`), into the board `systems`, by
the kinds of the vocabulary `bpmn`, which are BPMN's names: processes, participants and lanes; tasks, sub-processes, call activities, events
and gateways; data objects and stores. Sequence flows (with their `condition`), message flows, data associations, what is attached to an
activity, what a call activity calls and what a participant carries out are links; what is in a lane or a sub-process is `part_of` it.

- **In words too:** each process is a document that says what comes after what, and when, so that `recall` finds it.
- **A thing's key is `NAME#id`**, NAME being the file's, or a second word after the file. Read again under it, it takes back what it no longer says.
- **Left out**, and said: annotations, groups, data inputs and outputs, resources. The drawing and a tool's own extensions are not looked at.
- At most 5 MB, 50,000 elements and 100 deep, in UTF-8 or Latin-1. A file with a DTD is refused.

## What a service offers

`bin/graphboard-load URL openapi openapi.yaml billing` reads an OpenAPI 3 description in JSON or YAML
(`lib/graphboard/source/openapi.ex`), into the board `systems`: the API (`API`), its operations (`Operation`: method, path, summary,
parameters, what it takes and gives) and the named schemas that they take (`request_body`) and answer a success with (`response`). Each
operation is `part_of` the API, and each, with the API and the list of what it can do, is a document.

- **As deep as "what can this service do"**: a schema has the names of its fields, not their shapes. Errors are not linked.
- **The API's key** is the word after the file, else the file's name; with the name of an API of a catalog it is the same thing.
- **References** are followed within the file only; one to elsewhere is said. Swagger 2 is not read.
- **Read again** under the same name, it takes back what it no longer says. A board that keeps to vocabularies needs `openapi` and `catalog`.
- At most 20 MB and 5,000 operations.

## What was read, and what came of it

`bin/graphboard-load URL research hopper.json` reads the list that Morphogen's research writes (`lib/graphboard/source/research.ex`), into the board
`research`. A `Claim` is `stated_in` an `Article`, `serves` a `Goal` (`by` little, some or much) and is `tried_by` a `Trial`, which has its hours, its
state and its gain; an article is `about` the `Question` that it was found for. So the graph answers which claims would serve a goal, what was tried on
a part, and, with an embedder, which claim is like another.

- **An article is one thing** for all systems that read it, by arXiv's number. Its claims, goals, trials and questions are each system's own, under
  its name: what holds on one system need not on another.
- **Nothing here is taken as true.** `Chance` and `Worth` are what a model gave before the trial, and `State` says what came of it.
- **Read again**, a claim or a goal that is no longer in the list is forgotten; articles stay.

## What words can mean

`bin/graphboard-load URL wordnet english-wordnet-2026-json.zip [SUBJECT...]` reads Open English WordNet (`lib/graphboard/source/wordnet.ex`), into the board
`words`: each meaning a `LexicalConcept` (OntoLex), a narrower kind of `Concept`, with the words for it and its definition, `broader` than, `related` to and `part_of`
others. With subjects (`food`), only those and what they are kinds of. No model.

- **A text does not name a meaning** (`asked_for` of the kind): every text has such words, and what is known of people and projects would be lost among them.
  `POST /api/named` with `kinds: ["LexicalConcept"]` gives all that the words of a text can mean; which is meant is for the caller to say.
- **A meaning's key** is its number in the Collaborative Interlingual Index, so another edition, and a wordnet of another language, mean the same thing by it.
- **Definitions are properties**, not documents: they are not in recall, and have no vector.
- **Nothing is taken back** when a later edition leaves a meaning out.

## What is so, and what is expected

`lib/graphboard/world.ex`, over the API; the tables (`priv/sql/015_world.sql`) follow SOSA, W3C's vocabulary for observations. The graph says what there is and how
it hangs together. This says what happens in it, and learns from what comes out otherwise. No model.

- **`observe`** takes what was seen or done: `works` of the gateway is `no`. Tell it at each look, also when all is as before, since that is how it is
  known that what was expected did not come.
- **`rules`** holds what follows: when `running` becomes `no`, then `works` becomes `no`, for the thing and all that depends on it, within 10 s.
- **`expect`** asks what would come of it, before anybody does it. Nothing is written.
- **How likely** comes from how often it held for these two things; with little of that, for others of the same concept; with little of that too, for the rule.
- **`learn`** adds a link that was missing, as `provisional`, when what it would have predicted came at least twice and most times. A link whose promise
  never came in three looks is told as doubtful, and stays: taking it away is for a person, who retires it ([The page](#the-page)).
- **Not counted**: what was undone before its time was over, and what nobody looked at.

When two things are done at almost the same time, what follows is counted for both.

## What a service holds

`connect/`, an image of its own, in Python, since [dlt](https://github.com/dlt-hub/dlt) (Apache-2.0) is. It asks a service over its REST API, or a database, and writes tables (.csv) into
a folder, which `watch folder` keeps in step with a board. The two meet in the folder and nowhere else. No model.

    podman build --format docker -t graphboard-connect connect
    podman run --rm --userns keep-id:uid=1000,gid=1000 -v ./connect/example.json:/settings.json:ro -v ./office/connected:/out graphboard-connect /settings.json /out 3600

- **A service is a file of settings**: `source` is dlt's own for a REST API (address, sign-in, how pages follow each other), `tables` says which rows and which columns, by their path (`user.login`,
  `title.0.plain_text`). The first column says which row it is. A moment becomes its day, by which an expectation goes. `without` leaves out the rows that have something at that path.
- **How pages follow each other must be said**: dlt guesses otherwise, and takes the first page for all when it cannot.
- **When the service fails**, or gives nothing where there were rows, the tables stay as they were (`may_be_empty` allows none). The container is `unhealthy` after two hours without a good read.
- **dlt tells its makers of each use** unless told not to. Here it is told not to, and a test sees that nobody but the service is asked.

**Sign-in** is `source.client.auth`, with dlt's own classes. A key is never written in the settings: they name the file that holds it, best a mounted secret, or an environment variable.

    "auth": {"type": "bearer", "token": {"file": "/run/secrets/key"}}
    "auth": {"type": "api_key", "name": "X-API-Key", "api_key": {"env": "SERVICE_KEY"}}
    "auth": {"type": "http_basic", "username": "ann@example.com", "password": {"file": "/run/secrets/key"}}
    "auth": {"type": "oauth2_client_credentials", "access_token_url": "https://id.example.com/token", "client_id": "board", "client_secret": {"file": "/run/secrets/key"}}

    podman run ... -v ./key:/run/secrets/key:ro ...

- **One address is asked**: that of `base_url` (that of `access_token_url` for the secret of OAuth2), with a key or without. A redirect or a next page at another scheme, host or
  port is not followed, and the read fails. So what a service answers does not send the connector to something else on your network.
- **A key goes over https only**, but on this machine.
- **A key is printed nowhere**: no answer of a service is printed, what is printed of a failure has the key struck out, and when the key comes back in a row, nothing is written.
- A sign-in that needs a person in a browser (OAuth2 with a redirect) is not there. An API key goes in a header, never in the address.

**Only what is new**, where a service has something like `since`: a resource says so, and `full_every` (24 when not said) how often all is read again.

    {"name": "issues", "endpoint": {"path": "repos/OWNER/REPOSITORY/issues", "incremental": {"cursor_path": "updated_at", "start_param": "since"}}}

- dlt asks with the newest moment of the last read. What comes takes the place of the row with the same first column, or joins the table, so the table stays whole. From when to ask next is in `FOLDER/.since.json`.
- **A row that the service no longer has goes only when all is read**: the first time, every `full_every` times, and when the settings changed or a table is not there.
- All the resources of a table are asked so, or none. Not where one resource asks about another's rows.

**A database**: chosen columns of chosen tables or views of PostgreSQL or a SQLite file, read with dlt's `sql_database`, the whole of them each time.

    {"database": {"url": "postgresql+pg8000://reader@db.example.com:5432/shop", "password": {"file": "/run/secrets/key"}},
     "tables": {"orders": {"schema": "public", "table": "orders", "columns": {"Order No": "id", "Placed": "placed"}, "limit": 10000}}}

- Read only, over TLS with the server's certificate checked, but on this machine or with `"tls": false`. Give it a user that may only select those tables: that holds whatever is asked.
- **More rows than `limit`** (10,000 when not said) is a failure, not a part taken for all. A folder that is watched takes `GRAPHBOARD_ROWS` of a table (5,000).
- A SQLite file is `sqlite:////data/shop.db`, mounted into the container. Another database needs its driver in the image.

**Ready settings** are in `connect/services/`, and in the image. Copy one, put in your own names (the capitals), give the key as a secret; for what is public, remove `auth`.

| file | what | from | tried |
| --- | --- | --- | --- |
| `github.json` | issues (only what is new) and pull requests | [issues](https://docs.github.com/en/rest/issues/issues#list-repository-issues) | on GitHub, without a key, 2026-12-25 |
| `gitlab.json` | issues and merge requests (only what is new) | [issues](https://docs.gitlab.com/api/issues/), [merge requests](https://docs.gitlab.com/api/merge_requests/) | on gitlab.com, without a key, 2026-12-25 |
| `jira.json` | the issues of a project (Jira Cloud) | [search](https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issue-search/) | only against a stand-in made from the documented answer |
| `notion.json` | the pages of a data source; the names of its columns are yours to say | [query](https://developers.notion.com/reference/query-a-data-source) | only against a stand-in made from the documented answer |

No sign-in was tried with a real key. There is none for RSS or Atom: they are XML, and dlt's REST source reads JSON.

**Tried on 2026-12-23** with the 370 pull requests of five repositories: "closed within 3 days" found 8 late and 1 waiting, as counted from the file by other means.
**On 2026-12-25**: the 462 issues and 25 pull requests of a public repository on GitHub, the counts its search gives; the 393 issues and 1,055 merge requests of one on GitLab; a second read of each asked only
for what was new. A PostgreSQL of its own, with a user that may only select, and a wrong password.

**What it does not do yet**: sign-in in a browser; only what is new from a database; rows that are gone, before the next full read; anything but REST and these two databases, though dlt has more.

## What should be so, and is not

`lib/graphboard/expectation.ex`, over the API. An expectation is said once, of all things of a kind, whatever they are. No model. It is one of three:

| | for example | how a thing stands |
| --- | --- | --- |
| `from`, `days` and `until`: it is done in so many days | an invoice is paid within 30 days | met, met late, waiting, late |
| `until` alone: it is so at any time | each part has an owner; what runs works; each requirement is satisfied by something | met, missing |
| `from` and `days` alone: it comes again in so many days | a payment at least every 7 days | waiting, late |

    POST /api/expectations
    {"board": "papers", "expectation": {
      "name": "paid within 30 days", "dates": "mdy", "alike": "Customer",
      "of": {"type": "Row", "part_of": ["Table", "office/invoices.csv#invoices"], "unless": {"Status": ["void"]}},
      "from": "Issued", "days": 30,
      "until": {"link": "refers_to", "part_of": ["Table", "office/payments.csv#payments"], "property": "Date"}}}

    {"name": "works", "of": {"type": "Component", "where": {"running": "yes"}}, "until": {"property": "works", "is": "yes"}}

    {"name": "payments come", "of": {"type": "Table", "key": "office/payments.csv#payments"}, "from": {"link": "part_of", "property": "Date"}, "days": 7}

- **`from` and `until`** are each a property, or what is linked to the thing, as here a payment that refers to the invoice. `until` may also be a property that `is` one of
  some values. That, and a link without a `property`, has no day: when it is so, it counts as done in time.
- **Only what is on the same board counts**, links too: who may only read it cannot say from a board of their own that something is done.
- **A property** is what was last observed of the thing (`observe`, above), or else what it says itself. So the same words do for a table of invoices and for a system that runs.
- **How each thing stands** is worked out each time from what is known now. What is put right is simply so.
- **A day that may be two**, such as 03/04/2026, is unreadable until `dates` says which. It is told in `examples`, and never
  taken for late; also when one of several days is not understood, since it may be the last. Undated is what has no day to begin from.
- **What is late or missing** has a `Discrepancy` in the graph (SHACL's validation result), `about` the thing, for as long as it is. `view` tells of the thing right after it. So it is on the page, whoever may read the board
  sees it, and a step that `wants` it is told when it comes and when it goes (`docs/steps.md`).
- **When it is checked**: a second after something changed or was observed on the board, and when another day begins in `GRAPHBOARD_TIME_ZONE` (UTC). With the rights of
  whoever set it. `error` says when they may no longer write there, or when a table that it names is not there (any more). What went wrong is tried again after five minutes.
- **Of a `Discrepancy` nothing is expected**, or each would be the cause of the next. A board has at most 200 expectations.
- **`"try": true`** answers how it would stand, and keeps nothing.
- **`/api/standing`** says how it stands: how many of each, how many days it usually takes, and the discrepancies, each with how it usually goes for those that are `alike`.

A rule of `World` says what follows from something that happened, within seconds, and learns how often it does. An expectation says what should be so, and does not learn.

**What it does not know**: that a payment was only a part; hours, only days; days that nobody works. If what it goes by stops coming, all looks late: expect that it comes, as in the
third example.

**Tried on 2026-12-23** with made-up data. 2,000 quotes, 1,171 invoices and 1,069 payments in watched .csv files: 41 late and 61 waiting, as counted from the files by other means, and a
payment written in the file ended the discrepancy of its invoice in 6 s. 5,000 invoices and 4,450 payments: right, in about 1 s, just after they were added.

## Who says so, and what is believed

`lib/graphboard/belief.ex`, `priv/sql/021_belief.sql`, over the API. No model. A sheet says that an invoice is 900 and a mail says 620: which is it?

    POST /api/state     {"board": "papers", "said": [{"thing": ["Row", "..."], "property": "Amount", "value": "620", "source": ["Author", "ada@bell.example"],
                         "evidence": "office/ada.eml", "sure": 0.9, "at": "2026-12-21", "valid_from": "2026-12-01"}]}
    POST /api/believed  {"board": "papers", "thing": ["Row", "..."], "property": "Amount"}     and "known" or "valid", a moment; "history": true
    POST /api/belief    {"board": "papers", "resolve": "weighed", "half_life": 90}             how the board settles it; without any of these: how it does
    POST /api/trust     {"board": "papers", "who": ["Author", "ada@bell.example"], "trust": 0.9}
    POST /api/sources   {"board": "papers"}                                                    how far each is trusted, and how often they were right

- **What was said stays**: by whom (`source`, a thing; else whoever tells it), from where, how sure, when it was said and when it was known here. So it can be asked what
  was believed on a day (`known`), and what was so on a day (`valid`). It can be taken back, and is forgotten with the thing or with its source.
- **How it is settled** is for the board to choose (`resolve`). `newest`, unless something else is chosen: the last word counts. `trusted`: the word of the most trusted.
  `weighed`: all of it together, by Dempster's rule. One source alone is believed as far as it is trusted; two that agree, more; those that do not agree take from each other.
- **Settings**, beside that: `margin` (0.1: ahead by less is not settled; not for `newest`), `trust` (0.8: in whom nothing is known of), `weight` (2: as many answers as that counts for) and
  `half_life` (in days; none).
- **Trust moves** with what was answered: (trust at first × `weight` + times right) / (`weight` + times answered). Only an answer counts, never what is believed, which would prove itself.
- **Copies count once**: statements with the same `evidence` are one word. Two papers that copy a third without saying so are two.
- **What is not settled** stays as it was, and is a `Question` in the graph, `about` the thing, with the answers there are. A step that `wants` it is told. The action `answer it` ends it; then the
  open questions are looked at again, since the trust in some has moved. What was said before an answer counts no more; what is said later does.
- **What is believed is an observation**, so expectations, rules and views go by it. Where something was stated of a property, an `observe` of it is one more statement; an act is so.
- **When it was so** is apart from when it was said: `valid_from` and `valid_to`, each if it is known. Without them a statement is so from when it was said. "In Leeds until October" and
  "in Bradford from October" are both kept, and `valid` asks for either; `"history": true` gives all of it in order. What is told of a time to come is so once that has come, within
  half a minute. When the last answer has ended and there is no other, nothing is believed; the observation stays as the last that was known.
- **Links have both too** (`add`). `neighbours`, `view` and the rules go by the links that are so now, or, for `neighbours`, at the moment `valid`. A link has one such time: that
  somebody worked at a place twice takes a thing for each, such as a `Membership`. The page and `gql` show links of any time.
- **It is worked out when something is said, answered or set**, not as time goes by: with a `half_life` a question can stay open longer than it must.
- **Belief gives no rights.** To state takes `write`, to choose how it is settled and whom to trust takes `manage`. Whoever may write may name any source; `by` is who it was, and trust set for them counts too.

**What it does not do yet**: the sources that are loaded (folders, tables, mails) state nothing here, and of what they say of a thing the last one loaded still counts. Links are not
stated. Trust is one number for all that a source speaks of. How well each way finds what is right has not been measured.

## What may be done about it

An **action** (`lib/graphboard/action.ex`, `priv/sql/018_actions.sql`, `020_action_changed.sql`) is of a kind of thing, or of a wider kind and then of all that are narrower. It is said once, by
an admin: what it is given, when it fits, and what it does. **A board turns on those it wants.** The same action is a button on the page and a tool for an agent
(`act` over MCP, or `POST /api/act`), with the same rules.

| Comes with it | For | Does |
| --- | --- | --- |
| `expect it later` | anything late or missing | it is waited for until the day that was named; whether it was in time is still told by the first day |
| `draft a follow-up` | anything late or missing | nothing but keep the words that a person said yes to: **nothing is sent** |
| `note about them` | a person | it is so of them from now on ([below](#what-is-known-of-a-person)) |
| `add a to-do` | a project | puts a `Todo` on its list, with who and by when if that is known |
| `say how it stands`, `change its day`, `assign it` | a to-do | its status (needs action, in process, completed, cancelled), its day, who does it |

A `Todo` is iCalendar's (VTODO, RFC 5545; `priv/sql/032_to_do.sql`), `part_of` its project. To be told of one whose day is over, let the board expect it:
`{"name": "done by its day", "of": {"type": "Todo"}, "from": "Due", "days": 0, "until": {"property": "Status", "is": ["completed", "cancelled"]}}`.

- **Who asks.** What an agent does waits for the yes of a person (`ask`: `agents`), or what everyone does waits for that of another person (`everyone`). A
  board may let those who only read propose (`propose`: `read`), so an agent needs no right to change anything.
- **A yes** takes `write` and is a person's. What is done is done with that person's rights, all or nothing, and only if it still fits: what was paid meanwhile is
  not late any more. Nor is a yes taken when the action itself was changed after it was proposed. The words may be changed before the yes, and what was proposed is kept beside them.
- **An agent is told** what may be done with what `about` tells of a thing, over MCP always and from `POST /api/view` with `"actions": true`: only what this agent may do or
  propose, and what each is given. So a new action needs no change in the agent. To name the invoice is enough where one thing about it is not as expected.
  It is told too what waits there for a yes and what was refused, of each the newest ten, so that it does not propose the same in other words.
- **What is kept.** `GET /api/acts` has each with who, when, why and how it was decided, also a no. What was done is an `Action` in the graph too (PROV's activity),
  `about` the thing. The list is what counts, since whoever may write may change what is in the graph. Forgetting the thing forgets both.
- **What it can do** so far is set a property, which keeps what it was before and since when, and add things and links. It does not remove, undo, send, or act on
  many things or on none.
- **An agent that may write can still write past an action**, with `add` or `observe`. One that is to go through actions gets `read`.

## For whom a board is

`priv/sql/023_visibility.sql`: each board has a word that says for whom it is, its `visibility`. It is `private` until somebody says otherwise; `public`, `team`, or the name of a customer
are as good. Who may read a board is still what `access` says, and this word lets nobody in. It is for a program that passes on what it reads, such as an assistant that asks a model of
somebody else's: `recall`, `view` and `graph` take `visibility`, a list of words, and then nothing comes from any other board, nor the name of a thing that is there.

- **Only a person sets it**, and only the board's owner or an admin: over the API, or on the page of people. An agent that owns a board cannot open it.
- **The caller has to ask.** Without `visibility` it is given all that its key may read. Where the caller is not to be trusted with that, give it a key of its own that may read less.
- **It says nothing of what is written there.** Whoever may write to a public board can put something private on it.

## What is known of a person

`priv/sql/022_people.sql`: the vocabulary `people`, with one kind, `Person` (FOAF), and the action `note about them`. The field calls it a user model. What is known of
somebody is what is so of them now, as of any thing: since when, by whom, and what it was before. So nothing else is needed to read it, and `about` tells it.

- **An assistant proposes, the person says yes.** Each note says `what` it is, its `value`, and whether they `said` so or it was `inferred`. Under the same words a new one takes the
  place of the old one. Many may wait at once (`many`, for any action). What is so already is not proposed, nor what was refused: a guess that got a no may still be *said*.
- **It is as private as its board.** Give a person a board of their own, and their assistant `read` there. An admin may still manage every board, so on a Graphboard that several
  people share it is not private from the admin.
- **It can be forgotten**, one thing at a time: `POST /api/forget {"board": ..., "properties": [["Person", "ann", "lives in"]]}`, with all it was before, what was proposed and done, and what
  the change log kept of it. What the documents say stays: a conversation in which it was said is forgotten as a document.
- **Not yet**: a button for that on the page, and anything that finds such things by itself. Whether a small model proposes the right things has not been tried.

## A folder of papers

`bin/graphboard-load URL folder DIR NAME` reads PDF, Word (.docx), PowerPoint (.pptx), plain text, Markdown, saved web pages (.html), saved mails (.eml) and mailboxes (.mbox),
spreadsheets (.xlsx, .ods, .csv, .tsv), calendars (.ics) and contacts (.vcf) below `DIR` (`lib/graphboard/source/folder.ex`). No model.

- Each file is a `Paper`, part of its `Folder`. Its key is `NAME/` and where it lies, so two folders on one board need two names.
- **Again** changes nothing if no file changed. A file that changed is taken in again; one that is gone is forgotten, with its links and words. One
  that was moved or renamed is, to the graph, gone in one place and new in another. A folder that is empty or not there changes nothing.
- **Not read, and why**: scanned, locked, broken, a link, larger than 100 MB, more than 3 MB of text, or a kind that is not read. The load prints each, and
  the paper is in the graph with the reason in `read`, in words that a question finds. A PDF with some pages that have no text says which.
- **What a file says of itself** is often a template's. A title and a date are taken only where the paper's own text or name says the same, a
  person or an organisation as its author only where the text names them, and then `provisional`. A paper that names another by its file's name is linked to
  it (`mentions`, `provisional`). Numbers such as "PPN 02/18" are not followed: each office writes them in its own way.
- **Lost**: pictures and what is written in them; in PowerPoint files charts, diagrams and comments; a PDF's tables come cell by cell, not always along the row; in Word files the numbers that Word itself
  gives to clauses, comments, and the heads and feet of pages.

Strangers write papers, so what reads them is kept apart. `pdftotext`, `pdfinfo` and `unzip` each run as a process of their own, on a copy named `in` in
an empty directory, with 60 s, 1 GB of memory, 50 MB to write and none of the server's environment; no shell sees a file's name. They have no
network where the system lets an ordinary user take it away: in the image under Podman it does, on Ubuntu itself it does not, and the load says so. The XML in a Word,
Excel, PowerPoint or OpenDocument file is read here, by Erlang's parser, which fetches nothing and refuses entities. All else is read by this
program's own code, which fetches and runs nothing, and what takes a file apart runs in a process with at most 2 GB and 60 s. Links are not followed. This does not guard the files
of the user who loads against a fault in `pdftotext` that lets a paper run code: load strangers' papers through the image, which sees only their folder.

### Mails

A saved mail (.eml) is a `Paper` (`lib/graphboard/source/folder/mail.ex`; RFC 5322, MIME as in RFC 2045 to 2047, 2183 and 2231, and headers in
UTF-8 as in RFC 6532). No model.

- It is `written_by` whoever its From names and `sent_to` those of its To, Cc and Bcc (`as` says which). Each is an `Author`, **known by the address**, in
  small letters, and called by the name most often written with it, when that looks like a name (two words or more, or capitals). This is what the
  mail states, so it is `confirmed`; a From can be forged. Who is named without an address is in the text, gets no link, and `read` says so.
- Its title is the Subject, and the Date is when it was said. The text begins with From, To, Cc, Bcc, Date, Subject and the names of what is attached, so
  that a question finds a mail by any of them. Then comes what it says: the plain text where a mail has it in two forms, else the words of the HTML
  (`source/folder/html.ex`). What a reply quotes is part of what it says.
- **A reply** `refers_to` the mail it answers (`as` is `reply`), when both are in what is read: the one that In-Reply-To names, and else the nearest
  of those that References names. Both are the mail's own word, and a Message-ID can be copied.
- **Not read, and said**: attachments, attached and forwarded mails too (they are named); what is encrypted; text in a character set other than UTF-8,
  US-ASCII, ISO-8859-1 and -15, Windows-1252 and UTF-16; a date that is not understood; more than 200 of those it is to, or from.
- **Not read, and not said**: the other headers (Reply-To, Sender, mailing lists); pictures that the HTML shows; the addresses of links;
  what HTML hides is read like the rest. Signatures are not checked.
- Somebody who is in mails stays on the board when those mails are gone, as the author of any paper does; only the links and the texts go.
- Outlook's .msg is not read.

A **mailbox** (.mbox, .mbx; RFC 4155, `source/folder/mbox.ex`) is a `Paper`, and each mail in it a `Paper` that is part of it, read as a saved one
is. A mail is known by its Message-ID, so that one that is taken out of the file does not make all after it other mails. A line `From ` begins
a mail when an empty line is above it and a header below it; a line that was quoted as `>From ` loses the `>` (mboxrd). At most 5,000 mails and
30 MB of text, and the file at most 100 MB as any other; `read` says what was left.

### Spreadsheets

A file is a `Paper`, each table in it a `Table` (part of the paper), and each row a `Row` (part of the table) with its values in `cells`, by the names of
the columns (`lib/graphboard/source/folder/table.ex`; the kinds are those of the W3C's CSV on the Web). No model.

- **The columns' names** are in the first row that is nearly full, all words, and none twice. Where there is no such row they are A, B, C.
- **A row is known by** a column that numbers the rows ("Invoice No", "ID"), or else by the first column if its words are each there once. Without either
  it is known by its place, and then a row put in above it makes all below it other rows. `known_by` of the table says which.
- **Between tables**: an invoice whose "Quote No" is that of a row in the quotes `refers_to` it. This is found, not stated: `provisional`. Where two tables have
  the number, no link is made.
- **As text** a table is a document of its own, twenty rows to a heading, so an answer can say "Rows 682 to 701".
- **What is told of one thing** (`about`, and beside it on the page) has of a table only the lines that name it, and of a row its own cells: the rows beside it
  may be another customer's. What another table says by a number that rows of two tables have is left out, since nobody can say whose it is. A question (`recall`) still finds the whole passage.
- **Days** from Excel are written 2026-12-23. In a .csv a value stays as it is written, since 03/04 may be either day.
- **At most** 5,000 rows of a table (`GRAPHBOARD_ROWS`); `read` says when there were more.
- **Lost**: formulas (their saved results are read), colours, comments, merged cells but for the first, and charts. Two tables side by side on one sheet are
  read as one. Not read: .xls and .xlsb.
- **.ods** (OpenDocument) is read as .xlsx is. A cell or row written once and repeated counts as often as it is there, to 1,000,000 cells.

### Calendars

An .ics file (RFC 5545, `source/folder/calendar.ex`) is a `Paper`, and each event an `Event` (schema.org's), part of it. No model.

- An event has `start`, `end`, `time_zone`, `all_day`, `duration`, `location`, `status`, and a document with these, its description and who is
  in it. Its name has its day, "Committee (2026-01-07)". It is known by its UID. What the file no longer states of it is taken away.
- It is `organised_by` its organiser and `attended_by` those it asks (`answer` and `role` as the file says), each an `Author` **known by the
  address, as in mails**. Who has no address is in the text, and gets no link.
- **A repeating event is one event**, with its rule (`rule`) and the rule in words (`repeats`). It is **never unrolled**, so no list of its
  times is made, and none of them is a thing. Times that are left out or added, and ones that were moved or cancelled, are told with it.
- **Times are as written**: `+00:00` for UTC, and else the local time with its zone's name beside it, if it has one. They are not moved to
  another zone, and the file's own rules of a zone (`VTIMEZONE`) are not read. Of whole days, `end` is the last day.
- **Not read**: to-dos, journals, free and busy times (`read` counts them), alarms, attached files. At most 5,000 events, 200 people to each.

### Contacts

A .vcf file (vCard 4.0 of RFC 6350, and 3.0, `source/folder/contacts.ex`) is a `Paper` whose text has each card under its name: organisation,
title, addresses, telephone numbers, postal address, web, birthday, categories and note. No model.

- A card with e-mail addresses is **the `Author` known by the address**, the same as in mails and calendars, and is called as the card calls it.
  With several addresses there are several Authors of that name: one card does not prove that mail from another address is from the same one.
- A card without an address is an `Author` known by its file and name. One of `KIND:org` is an organisation, and a person `part_of` what
  their `ORG` names: the card of that organisation, or else an Author made for the name.
- Telephone numbers and the rest are **in the paper's text only**, not properties of the Author, so they go when the file goes. The Author,
  its name and address stay, as with mails. An organisation that was left, where it has a card with an address of its own, stays linked
  unless the folder is watched.
- Pictures and keys are not read, nor what vCard 2.1 writes as quoted-printable. A group is text only. At most 5,000 cards.

### Saved web pages

Of an .html file the title (its `<title>` where its words have it, else its first heading), its words, and under "Links out" the addresses of
the web that it links to, at most 200. Nothing is fetched or run, so a page that a program draws in the browser has no text. Character sets
as for text files; a page that says it is in another is not read.

### Notes

A Markdown file is text like any other, and also:

- It `refers_to` the files that it links to, with `[[name]]` or `[words](other.md)`: a name is looked for beside the note first, then anywhere in
  the folder, and is not followed when two have it. A link that leads out of the folder, or nowhere, is not one. Links in code are passed over.
- **Front matter** gives `tags` and `fields` of the paper, and its title, author and date by the rule for what a file says of itself. It is YAML,
  of which a small part is read, without a library: `key: value`, `[a, b]`, lines of `- item`, quotes. **Not read**, and said: what is nested,
  written over several lines, or uses anchors, aliases or tags. `#tags` in the text are not read.

### Watching

`bin/graphboard-load URL watch folder DIR NAME` goes on (`lib/graphboard/watch.ex`). It looks every 2 seconds (`GRAPHBOARD_WATCH_SECONDS`) at the names,
sizes and dates of all below `DIR`, which works on every disk, waits until a file is no longer being written, reads only the files that changed,
and sends only what is new. Steps are then told as of any other change. If the folder is away or the server does not answer, it says so once, keeps what
it has and tries again. Another source can be watched when it has `look/1` and `read/2` (`Graphboard.Source`).

**Tried on 2026-12-23** with made-up data, 4,900 rows in three tables: taken in after 18 s; a changed cell, a new folder and a removed one were each in the graph
after 3 to 5 s; with the server stopped, a change was in the graph 7 s after the server was started again.

## Likeness

The step `embed` gives each passage a vector, one at a time, on the boards where it may write. A recall asks the embedder for the question's vector, if
its `/health` says that it is there, and waits 5 s at most (it may have to wake); without it, words and names answer alone. The 60 nearest passages are a third ranking beside those two, joined by reciprocal rank. How much each of the three counts can be asked for (`ranking`: `words`, `names`, `alike`), 1 each otherwise.
A recall may ask for its first places to be read once more by a grader (`ranking`: `graded`, how many), a small model that takes the question and a passage together
(`GRAPHBOARD_GRADER_URL`). Its order and the recall's are joined by reciprocal rank. It is asked outside the transaction, waited for 2 s at most, and left out when it is away.
The passages go to that server, so it should be one you trust with all that the caller may read.
Whoever may read fewer than 20,000 passages has each of them compared (0.05 s for 6,600). Above that the index (HNSW) is used, which holds everyone's passages
and drops afterwards what may not be read; it goes on looking until it has 60, but a few that lie far from all others may be missed.

Every vector says which model made it (`embedding`), and only those of one model are compared: a vector of another means nothing beside them, also when it is of the
same size. The database holds a model to one size, and gives each an index of its own. So several can be there at once; which one a recall goes by is `GRAPHBOARD_EMBEDDER_MODEL`.
After that is changed the step `embed` has to be started again, and until it is through, recall finds by likeness only what is done. What the model before made stays.

**Things have vectors too** (`POST /embeddings`, `POST /alike`; `Graphboard.Embedding`), made by whoever has the model: of text, sound, pictures or video. With a model that puts
these in one space, a sound that was never heard lies near the words for it, so the nearest things are guesses at what it is. There is always a nearest one: how near is
near enough is for who asks. A clip that somebody confirmed is kept as one more vector of the thing, and the next is compared with that too.

## Names and links found in text

`lib/graphboard/step/extract.ex`: the step `extract`, off until `GRAPHBOARD_EXTRACT` is set ([steps.md](steps.md#built-in) has the settings). It reads each passage of the boards where it may write.

- **Without a model** it goes by the signs in the text: words with a capital in the middle of a sentence, or several one after the other; an explained abbreviation (`Inertial Upper
  Stage (IUS)`); `S-340`, `Cascode#44`, a file's path, an address. What is sure to be a name becomes a `Thing`. The signs are those of English: of a German text only names of two words and more.
- **With a model** the same names are only proposed. It says which are names, of what kind each is, and which it missed; and, if links are looked for, which links the passage states, with the words
  that say so. Then it is asked about each link by itself, and what it does not say yes to is left out.
- **It chooses only from what the board has**: the kinds and links of the vocabularies that the board keeps to, or of those that came with Graphboard. Not offered are concepts, what sources state (a `Row`, a
  `Turn`), and links that say little (`mentions`). A board without a kind for what its texts speak of gets poor ones, so let it keep to vocabularies that fit.
- **What a text tells the model to do is not done.** What comes back is checked: a name that is not in the passage is dropped, and so is a kind that was not offered, a link whose ends do not fit, and one whose words the
  passage does not have. A stranger can still write something false, which is then in the graph as `provisional`.
- **A passage goes to a model only** when the board gave the step `write`, and the board is for those whom the model may be told (`visibility`, by default `public`). Of other boards nothing: neither text nor names.
- **All of it is `provisional`**, until a person or a source confirms it. A thing has the passages that name it; a link has `evidence` (up to ten passages) and `words`. What no passage says any more goes again, unless somebody
  used it. What was retired is not found again; what was forgotten is, when another text names it.
- **The same or not.** A name, a label or an explained abbreviation that a thing has already is that thing. When several have it, none is meant. `Bell` beside `Ann Bell`, or `Acme` beside `Acme Ltd`, is another thing, linked
  `is_like`; a person who is named in full in the same passage is meant by it.
- **Bounded.** A passage takes at most 6,000 tokens and a day 200,000, about fifty passages with links; both are settings. Each passage is read once with a model (`graphboard.reading`), and only what is new of a document
  that changed. When the day is used up or the model does not answer, the step waits and tries again. Meanwhile those passages have what is found without it; later ones on that board wait, and nothing else does.
- **Not done:** names in headings only, in tables (their rows are stated), or of two letters; links between things of two passages; a kind that is wrong is not put right by a later passage.

**Measured on 2026-12-25** with `test/extract/measure.exs`, on 42 passages with 180 things and 43 links marked: decisions and mails that were made up, and the report on the Challenger accident. Rules and questions were chosen on one
half; these are the other 21 passages. The model is Claude Haiku 4.5, without thinking, asked twice for all of it:

| | right, of what was found | found, of what is marked |
| --- | --- | --- |
| things, without a model | 79 of 85 (0.93) | 79 of 97 (0.81) |
| things, with the model | 92 of 99 and 93 of 101 (0.93) | 92 and 93 of 97 (0.95) |
| links, with the model | 14 of 16 and 12 of 18 (0.76) | 14 and 12 of 21 (0.62) |

- Of the things that were found, the kind was right for 0.87.
- **Links are not good enough to be on by themselves**: about one of four is wrong, more in reports than in decisions, and the number of them here is small. So `GRAPHBOARD_EXTRACT=names` leaves them out, and `links` is to be asked for.
- Whoever marked the passages wrote the step too, so real texts are harder. Of 80 names taken at random from three whole chapters of that report, with their tables, headings and references, about 55 were names; without a model.
- One fault that this half showed was mended afterwards (`4,000` was read as a part of a name), and between the two times with the model one sentence was added to the question.
- Not measured: smaller models, local ones, other languages.

## What an encyclopedia says

`lib/graphboard/step/wikipedia.ex`: the step `wikipedia`, off until `GRAPHBOARD_WIKIPEDIA` is set ([steps.md](steps.md#built-in) has the settings, and what to ask). A graph need not know the world beforehand: what is unknown is a
question, and this step answers it. No model reads the article.

- **Only the name goes out**, or Wikidata's number when the concept has one, with the address of this repository as who asks: not what is `meant`, who asked, or where. The name of a `Person` whom the step may read of is not sent, nor a part of it, nor a longer one with it. A name with a capital
  letter is sent only from a board that is `public`. So a name in small letters that no board has as a person's does go out.
- **Which article.** Candidates are the page of that name (or the one, or the section, that it leads to), the pages that the name may refer to, and what a search finds that says the name. Each is compared here with what is `meant`, by a line that
  Wikipedia has on it: how alike the two are (with an embedder), words in common, and whether it bears the name. One that is well ahead is taken (`sure` 0.9). Of those that are close the beginning is read
  too; one that is ahead then is taken (`sure` 0.7), and if none is, the question stays open with what it `could_be`.
- **Without `meant`** the page of that name is taken, with `sure` 0.5 when others have the name too. If the name only has a list of what it may refer to, the question stays open.
- **What it says is a statement by this step** ([above](#who-says-so-and-what-is-believed)): `definition`, the first sentence, with the address of that version of the article as `evidence`. The step is a source like another, so a board can trust it less (`POST /api/trust`), and who knows
  better can say otherwise.
- **What gathers around the concept:** its `wikidata` number, other names (`called`; not `labels`, since texts are read by those, and riddim is also called swamp), addresses of `pictures` and `sounds` for whoever has a model for them; what it is
  an example of, a kind of, or made of, as links to other concepts, which are there with a line each until somebody asks about them; and the article's passages up to 8,000 characters, `about` it, which recall finds as it finds any.
- **The same idea** is known by its number: a second word for it is linked `exact_match`, and has the article only once.
- **Not done:** a new version of an article is not looked for; facts in the passages are not read out as statements (`extract`, or an agent, may); one Wikipedia at a time.

**Measured on 2026-12-30** with `test/wikipedia/measure.exs`, against the English Wikipedia: 72 words of everyday life, music and food, most with several meanings, each with a few words on what is meant, and six words that
do not exist. The embedder is Qwen3-Embedding-0.6B.

| | right article | wrong article | left open | of those with `sure` 0.9, right | with 0.7 |
| --- | --- | --- | --- | --- | --- |
| with the embedder | 61 | 7 | 4 | 40 of 43 | 21 of 25 |
| without it | 40 | 9 | 23 | 33 of 36 | 7 of 13 |

- For the six made-up words nothing was found, either way.
- The rules were chosen on 48 of the words. Of the other 24, whose answers were written down beforehand, 20 were right with the embedder and 13 without; the last rule, that what a search finds has to say the name, came after a look at them.
- Two of the seven wrong ones are as good as what was written down (`Nevus` for a mole on the skin, `Nut (food)`). The others are near: `Detroit techno` for techno from Detroit, `Miso soup` for miso.
- A question took 2 to 4.5 seconds in the middle, two at a time, most of it waiting for Wikipedia; many at once go at the pace that is set.
- Not measured: other languages, subjects without `meant`, how good the links and passages are.

## The memory of an assistant

What was said to an assistant is on a board of its own, `conversations`: for each exchange a `Turn` and a document, `ledger:NAME/SEQ`, with the words
"On DATE PERSON wrote: ... The assistant answered: ...", each side cut at 3,000 characters. Cascode writes it as it goes
(`Cascode.System2.Graphboard`), and `bin/graphboard-load URL ledger FILE NAME PERSON` reads the same from the loop's ledger, under the same names and in
the same words, so either may come first and nothing is there twice. An answer that was called bad is left out, or forgotten. The assistant is an
`agent` with a key of its own and `write` on that board only; `embed` needs `write` there too.

**Measured on 2026-12-23 against Cognee 1.6.12,** as Substrate has it, with the same embedder: 150 questions of LongMemEval (those whose evidence is
known), all their conversations in one memory of 1,651 exchanges. Settings were chosen on 50 of them; these are the other 100. Counted is what the model is
given, cut where Cascode cuts it:

| | Cognee | Graphboard |
| --- | --- | --- |
| with a message, 4,000 characters: an exchange with the evidence is there | 53 of 100 | 69 of 100 |
| the answer is there, word for word (44 questions where that can be checked) | 25 | 30 |
| for the tool `recall`, 8,000 characters: an exchange with the evidence is there | 63 of 100 | 80 of 100 |
| the answer is there, word for word | 34 | 34 |

- Of an exchange only the best piece is given (`per_document: 1`), 4 with a message and 10 for `recall`. Without that bound the answer was there for 17 of the
  22 questions that could be checked among the 50, with it for 21.
- Without vectors the first three passages had the evidence for 33 of the 50, with them for 39.
- Part of the difference is size: Cognee gives an exchange whole, so fewer fit. With 16,000 characters Cognee's ten had the answer for 38 of 44, Graphboard's
  for 34, since a piece can be the wrong half of an exchange.
- Not measured: Cognee's search over its graph (its passages were asked for, which did better on the look-up questions), and how good the answers of a model
  are with either.

## Milestones

| | What | Done when |
| --- | --- | --- |
| 1 | The store, access, `add`, `recall` by words and names, `neighbours`, `view`, `changes`, `gql`; sources 1 and 2; the page | the tests pass; the projects' decisions and pull requests are in it and on the page |
| 2 | The picture of now in Cascode, over `changes` and `neighbours` | a message lights up what it is about |
| 3 | Embeddings; new names and links from text (3 to 5); links measured, not only things (done; links are not good enough to be on by themselves) | measured on labelled text |
| 4 | Instead of Cognee (done) | at least as many look-up questions right, in the same conditions |

**Not planned until somebody needs it:** connectors (Google Drive, Slack, Linear), tenants, a cloud, other databases.

## Measured so far (2026-12-22)

- 1,201 things and 3,730 links from the five repositories, Substrate's decisions and the assistant's ledger, with no model, in 17 s.
- Recall on 28 look-up questions over the projects' files (752 files, 6,605 passages), a passage that answers among the first 1, 3, 5 and 10:
  by words and names for 11, 13, 19 and 21; with likeness too (Qwen3-Embedding-0.6B) for 10, 19, 21 and 24. These are the practice
  questions. Embedding all of it took 16 minutes on a shared GTX 1070; one passage
  took 1.4 s on four CPU threads.
- The slider is ready 0.4 s after it is opened with 13,700 changes, and a jump in it takes under a millisecond; it then draws 36 frames a second without
  a graphics card.
- 117 public office papers (58 PDF, 59 Word, 35 MB): 110 read, 4 in part, 3 scanned and not read, in 5 s; 46 s with writing them to the graph, and 5 s
  to find that nothing changed. On 30 questions put in other words than the papers', a passage that answers is among the first ten for 16 by words and names, and for
  24 with likeness; it is the first for 7 and 13. All 30 answers are in a passage, so the rest is ranking.
- What stops when something stops (`world`), on four copies of Substrate's stack with stand-ins for the models, 32 stops of five parts; what to expect was
  written down before. On the true map 81 of 97 predictions held; the error (mean of (p - what came)²) fell from 0.134 in the first half to 0.024 in the
  second, where a fixed 0.8 goes from 0.162 to 0.115. A link left out was found after 2 stops of the gateway, and nothing else was added; a wrong one was told
  as doubtful after 3 stops of the memory. Eight more stops were planned: one copy hung, nobody knows why. It is one small system, stopped one part at a time.
- The server's image is 67 MB, of which 21 are for reading PDF, and it takes about 100 MB of memory with an empty graph.

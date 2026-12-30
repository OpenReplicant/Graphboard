# Steps

A step is a program that is told what changed in the graph, and may answer with something to add. What it adds is a change too,
which another step may want. So steps are written, added, replaced and turned off one at a time, in any language, and there is
no pipeline to define: a step that wants documents and adds things comes before one that wants things.

## Write one

A step is an HTTP server. Graphboard sends it a POST:

    {"step": "addresses", "board": "work",
     "changes": [{"seq": 7, "at": "...", "board": "ID", "op": "added", "what": "document", "id": "ID", "by": "ID",
                  "data": {"uri": "...", "title": "...", "about": "ID of a thing, or null"},
                  "passages": [{"id": "ID", "n": 0, "head": "title and headings", "text": "..."}]}]}

They are changes of one board, oldest first, at most 20. `what` is `node`, `edge` or `document`; `data` is what it is now, for a thing with
`type`, `key`, `name`, `props` and `status`, for a link with `source`, `target` and `relation`; of what was removed, only its kind. A document that is there comes with its `passages`.

It answers 200 with nothing, or with what `POST /api/add` takes: `nodes`, `edges`, `documents`. This one makes a thing of each web address
that a document has, and links it to what the document is about:

```python
import json, re
from http.server import BaseHTTPRequestHandler, HTTPServer

class Step(BaseHTTPRequestHandler):
    def do_POST(self):
        nodes, edges = [], []
        for change in json.loads(self.rfile.read(int(self.headers["content-length"])))["changes"]:
            for passage in change["passages"]:
                for url in re.findall(r"https?://[\w./-]*\w", passage["text"]):
                    nodes.append({"type": "Thing", "key": url, "name": url})
                    if change["data"]["about"]:
                        edges.append({"source": change["data"]["about"], "relation": "refers_to", "target": ["Thing", url]})
        answer = json.dumps({"nodes": nodes, "edges": edges}).encode()
        self.send_response(200)
        self.send_header("content-length", str(len(answer)))
        self.end_headers()
        self.wfile.write(answer)

HTTPServer(("127.0.0.1", 9000), Step).serve_forever()
```

An admin adds it, says what it wants, and gives it access to a board, as anyone else:

    curl -H "authorization: Bearer $KEY" -H 'content-type: application/json' http://127.0.0.1:8120/api/steps \
      -d '{"name": "addresses", "runs": "http://127.0.0.1:9000", "wants": {"what": ["document"], "op": ["added", "changed"]}}'
    curl -H "authorization: Bearer $KEY" -H 'content-type: application/json' http://127.0.0.1:8120/api/access \
      -d '{"board": "work", "principal": "addresses", "level": "write"}'

It begins with what is there already.

## What holds

- **It may be sent the same changes twice**, after a crash, so it must be safe to repeat. Adding is: the same again changes nothing.
- **Nothing is passed over.** How far it has read moves only when it has answered and the answer is in the graph. After any other status, no
  answer within 5 minutes, or an answer that cannot be added, the same changes come again after 1, 2, 4 ... seconds, at most 5 minutes; until
  then it goes no further on that board, and its other boards go on. To pass over a change that it can do nothing with, it answers with nothing.
- **It has a principal of its own**, of the same name, and reads and writes what that may: `read` to be told, `write` to add. A board it is given
  later is read from its beginning. It is never sent what it wrote itself. Two steps can still send each other round, if each adds something new every time.
- **What it adds is `provisional`** unless it says `"status": "confirmed"`, and its `origin` is the step's name.
- A link with an end that is not there is left out, so send the thing with it. An answer has at most 10 MB.

## A policy: a step without a program

Often all that is wanted is "when this happens, and that is so, tell somebody". That is a step with a `policy`, which is only said:

    {"name": "late-and-unhappy", "runs": "board", "policy": {
      "on": [{"all": [{"field": "data.type", "eq": "Invoice"}, {"field": "data.props.status", "eq": "late"},
                      {"not": {"field": "old.props.status", "eq": "late"}}]}],
      "where": [{"as": "customer", "of": "thing", "link": "billed_to"},
                {"as": "complaint", "of": "customer", "link": "raised_by", "way": "in", "when": {"field": "props.status", "eq": "open"}}],
      "give": {"type": "invoice.late", "data": {"text": "{thing.name} is late, and {customer.name} has complained: {complaint.name}"}}}}

`on` looks at the change alone, in memory; only when it is met is the graph asked for what is in `where`. `give` is the message. With `runs` as a
URL the message is sent there, as a CloudEvent; with `board` it is a `Message` on the board, which an agent's session can follow. The step's
principal needs `read` on the board, and `write` to put messages there. `Graphboard.Policy` says the rest. `POST /api/policies/try` takes a
`board` and a `policy`, and says what it would have told of the last changes, without sending anything.

It tells only what happens after it was made. When two things have to be so, either may come last, and a policy begins at one of them: make one
for each. A change has `old`, all that the thing was before, so "became late" is not "is late".

## Manage them

| Call | Does |
| --- | --- |
| `GET /api/steps` | each step: what it runs and wants, how many changes it has `handled` and how much it has `added`, how often it has `failed` in a row, its last `error` (these of the board where it goes worst), and for each board that it may `read`, how many changes are `unread` and how often it `failed` there |
| `POST /api/steps` | adds one: `name`, `runs`, and if need be `wants` (lists of `what`, `op`, and `type`: the kind of a thing or link), `board` (the only one it is for), `key_from`, `active` |
| `POST /api/steps/NAME` | changes any of these but the name; `{"active": false}` turns it off, also in the middle of its work, and it goes on from there when it is turned on |
| `POST /api/steps/NAME/again` | starts it from the beginning of the stream |
| `DELETE /api/steps/NAME` | removes it and its principal; what it wrote stays |

`key_from` is the name of an environment variable of Graphboard, `GRAPHBOARD_STEP_...`, whose value is sent as a bearer key. The key itself is never stored.

## Built in

`embed` gives passages the vectors by which recall finds what is alike without the same words. It is there when `GRAPHBOARD_EMBEDDER_URL` is
set, a server with OpenAI's `/v1/embeddings` that gives 1,024 numbers (`GRAPHBOARD_EMBEDDER_MODEL`, by default `qwen3-embedding-0.6b`), and works on the
boards to which `embed` has `write`. Of a document that changed, only the passages that
are new get one. After a change of model, start it again: then all are done.

`extract` finds in texts what nobody has told the graph of: new names, of what kind each is, and links that a text states
([spec.md](spec.md#names-and-links-found-in-text) says how, and how well). It is there when `GRAPHBOARD_EXTRACT` is set, and works on the boards to which `extract` has `write`.

| Setting | Is | Without it |
| --- | --- | --- |
| `GRAPHBOARD_EXTRACT` | `names`, or `links` for names and links. Links take a model, and about one of four is wrong | nothing is looked for |
| `GRAPHBOARD_EXTRACT_URL` | a server with OpenAI's `/v1/chat/completions` that keeps to a JSON schema (`response_format`) | names by the signs in the text, all of the kind `Thing` |
| `GRAPHBOARD_EXTRACT_MODEL` | the model asked for there; one that does not think first, or give it more tokens | needed with a URL |
| `GRAPHBOARD_EXTRACT_KEY_FROM` | the name of the environment variable that has its key | no key is sent |
| `GRAPHBOARD_EXTRACT_VISIBILITY` | for whom a board has to be, so that its passages may go to the model: words with commas between, or `*` for every board, as for a model on your own machine | `public` |
| `GRAPHBOARD_EXTRACT_PASSAGE_TOKENS` | the most that one passage may take, question and answer | 6000 |
| `GRAPHBOARD_EXTRACT_DAY_TOKENS` | the most that all of them may take in a day (UTC) | 200000 |

After a change of model, or when a board was opened to it, start `extract` again: it reads what this model has not read yet.

`wikipedia` looks up what somebody on a board does not know ([spec.md](spec.md#what-an-encyclopedia-says) says how, and how well). It is there when `GRAPHBOARD_WIKIPEDIA` is set, and works on
the boards to which `wikipedia` has `write`. Give it `read` on the board that has your people: a name that somebody there has is never sent out. Who asks adds the `Concept`, and an open `Question` that is `about` it, in one call:

```json
{"nodes": [{"type": "Concept", "key": "riddim", "name": "riddim"},
           {"type": "Question", "key": "what is riddim", "name": "What is riddim?",
            "props": {"property": "definition", "state": "open", "meant": "a style of dubstep"}}],
 "edges": [{"source": ["Question", "what is riddim"], "relation": "about", "target": ["Concept", "riddim"]}]}
```

`meant` may be left out; it stays here. The question then has `title`, the article or why there is none, and `state` `answered`; or it is still `open` and has `could_be`, the articles that it might be. Change `meant` to have it looked up again.

| Setting | Is | Without it |
| --- | --- | --- |
| `GRAPHBOARD_WIKIPEDIA` | the language of the Wikipedia that is asked, such as `en` | nothing is looked up |
| `GRAPHBOARD_WIKIPEDIA_NAMES` | from which boards a name with a capital letter may be sent, by whom they are for (`visibility`): words with commas between, or `*` for every board | `public` |
| `GRAPHBOARD_WIKIPEDIA_CHARS` | the most that is kept of one article, characters | 8000 |
| `GRAPHBOARD_WIKIPEDIA_PAUSE` | the ms between two requests over time; after a quiet time the first 20 go at once. A question takes up to 9 | 400, which is 150 a minute; Wikimedia [allows 200](https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits) |

The passages are Wikipedia's, under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/): show the article's address, which each has, with what you show of them. A picture or a sound has a licence of its own, on its page at Wikimedia
Commons; only addresses are kept here. What is told of links is Wikidata's (CC0).

A built-in step is a module with the behaviour `Graphboard.Step`
and a line in `Graphboard.Step.built_in/0`.

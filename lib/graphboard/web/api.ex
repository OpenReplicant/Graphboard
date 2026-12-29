defmodule Graphboard.Web.Health do
  @moduledoc false
  def init(opts), do: opts
  def call(conn, _), do: Plug.Conn.send_resp(conn, 200, "ok")
end

defmodule Graphboard.Web.API do
  @moduledoc """
  The interfaces of `docs/spec.md` as JSON over HTTP, under `/api`, for whoever holds the key, or is signed in to the page:

  | | Takes | Gives |
  | --- | --- | --- |
  | `POST /add` | `board` (a name, made if new), `origin`, `nodes`, `edges`, `documents` | how many of each are new or changed, and the ends of links that were `missing` |
  | `POST /forget` | `board` (a name), `nodes` (`[type, key]`), `documents` (uris), `properties` (`[type, key, property]`), or `all`: true for the whole board | how many were forgotten |
  | `POST /recall` | `query`, `boards`, `limit`, `per_document` (the most passages of one document), `ranking` (`Graphboard.Graph.recall/3`) | `passages`, each with the `uri` of its document and its `place` in it (a page, or the headings above), and what the query `named` |
  | `POST /named` | `text`, `kinds` (only things of these; what words can mean, `LexicalConcept`, is given only so) | the known things it names, each with its `title` and the name of its board, `on` |
  | `POST /embeddings` | `board`, `model`, `kind` (`text`, `sound`, `picture`, `video`), `vectors`: a list of `thing` (`[type, key]`), `vector` and, if a thing has several, `part` | how many were kept (`Graphboard.Embedding`) |
  | `POST /alike` | `model`, `vector`, `boards`, `kind`, `kinds` (of things), `limit` | the `things` whose vectors of that model are nearest, each with how `alike` it is |
  | `POST /neighbours` | `ids`, `hops` (0 for the things alone), `limit`; to follow only some links: `links` (kinds) or `vocabularies`, and `way` (`out`, `in`, `both`); `valid`, a moment: by the links that were so then, else now | `nodes`, each with how many `links` it has, and `edges` |
  | `POST /view` | `view` (`about`), `ids` or `text`, `boards`, `max` | `text` |
  | `POST /gql` | `query`, `params` | `rows` |
  | `GET /changes` | `after` (a cursor, or `now`), `limit`, `wait` (seconds, at most 25, when there is nothing new) | `changes`, each with its own `cursor`, and in `was` what was another before, and the last `cursor` |
  | `GET /graph` | `boards` (names, with commas), `limit` | `nodes`, `edges` |
  | `GET /terms`, `GET /boards`, `GET /me` | | |
  | `POST /observe` | `board`, `seen`: a list of `thing` (an id or `[type, key]`), `property`, `value`, `at`, `acted` | what changed, and the `predictions` made of it (`Graphboard.World`) |
  | `POST /rules` | `board`, `rule` | what follows from a value, over which links, within how many seconds |
  | `POST /expect` | `board`, `thing`, `property`, `value` | what would come of it, each thing with how likely; nothing is written |
  | `POST /learn`, `POST /score` | `board` | links that were missing or promise what never comes; how good the predictions were |
  | `POST /expectations` | `board`, `expectation` (`Graphboard.Expectation`); with `"try": true` in it nothing is kept | how it stands now, as `/standing` |
  | `POST /standing` | `board`, and if need be the `name` of one | of each expectation how many things are met, waiting, late, missing or not understood, how long it usually takes, and the `discrepancies` |
  | `GET /actions` | `board`, if need be | what may be done about things, and for that board how each is turned on (`Graphboard.Action`) |
  | `POST /actions` | `action` | adds one or brings it up to date, for an admin |
  | `POST /allow` | `board`, `action` (a name), `on`, `ask` (`agents`, `everyone`), `propose` (`write`, `read`) | turns it on for the board, or off |
  | `POST /act` | `action`, `thing` (an id, or `[type, key]` with the `board`), `inputs`, `propose` | the act: `done`, or `proposed` when it waits for a yes |
  | `GET /acts` | `board`, `state` (`proposed`, `done`, `dismissed`), if need be | what was done and by whom, the newest first |
  | `POST /decide` | `act` (its id), `yes`, and if need be `inputs` that are to be another, and `why` | the act |
  | `GET /vocabularies` | | the sets of kinds that there are |
  | `POST /vocabularies` | `name`, `iri`, `about`, `terms` | adds one or brings it up to date, for an admin (`Graphboard.Vocabulary`) |
  | `POST /keep` | `board`, `vocabularies` (names) | the board takes only what is of these |
  | `GET /vocabularies/NAME` | | its kinds, each with `iri`, `match` (how it stands to that, if it is not it) and how many things or links are of it |
  | `DELETE /vocabularies/NAME` | | takes it out, when nothing uses it, for an admin |
  | `GET /vocabularies/NAME/turtle`, `GET /boards/NAME/turtle` | | it as Turtle (`Graphboard.Ontology.Export`) |
  | `GET /boards/NAME/json` | `limit` (10,000 things, those changed last first), `kinds` (with commas) | the board as `POST /add` takes it: `nodes`, `edges` |
  | `GET /ontologies` | `q`, `topic` | the catalog of published ontologies and repositories (`Graphboard.Ontology`) |
  | `GET /ontologies/search` | `repository`, `q` | what that repository has, for an admin |
  | `POST /ontologies/preview` | `name` of the catalog, an `address` or a `file`; `vocabulary`, `format` | what it would be here, for an admin |
  | `POST /ontologies/take` | the same, `terms` (IRIs), `names` (by IRI), `hash` (of the preview) | the kinds added, updated and used, for an admin |
  | `POST /access` | `board`, `principal` (names), `level` (`read`, `write`, `manage` or null) | |
  | `GET /modules` | | what this Graphboard is made of (`Graphboard.Modules`) |
  | `GET /steps` | | the steps, for an admin (`docs/steps.md`) |
  | `POST /steps` | `name`, `runs` (a URL, a built-in, or with a policy `board`), and if need be `policy` (`Graphboard.Policy`), `wants`, `board`, `key_from`, `active` | the new one |
  | `POST /policies/try` | `board`, `policy` (`Graphboard.Policy`) | what it would have told of the last changes; nothing is sent |
  | `POST /steps/NAME` | what is to change: `runs`, `wants`, `board`, `key_from`, `active` (false turns it off) | the step |
  | `POST /steps/NAME/again` | | starts it from the beginning of the stream |
  | `DELETE /steps/NAME` | | |
  | `POST /principals` | `name`, `kind` (`person`, `agent`, `role`) | the new one and its `key`, this once |

  400 says what was wrong, 403 that it is not allowed, 404 that it is not there or not yours to see,
  429 that this key asks too much at once.
  """
  use Plug.Router
  require Logger

  alias Graphboard.{
    Access,
    Action,
    Belief,
    Changes,
    Embedding,
    Expectation,
    Graph,
    Modules,
    Ontology,
    Policy,
    Step,
    Vocabulary,
    World
  }

  alias Graphboard.Ontology.Export

  plug :match
  plug :dispatch

  # what comes of a number where a text should be, and the like: nothing was done, since a transaction is all or nothing
  @wrong_form [ArgumentError, BadMapError, DBConnection.EncodeError, FunctionClauseError, Protocol.UndefinedError]

  @impl Plug
  def call(conn, opts) do
    super(conn, opts)
  rescue
    e in Plug.Conn.WrapperError ->
      why = Exception.normalize(:error, e.reason, e.stack)

      if why.__struct__ in @wrong_form and e.conn.state == :unset do
        Logger.warning("a request of the wrong form", crash_reason: {why, e.stack})
        answer(e.conn, {:error, "something in it is not of the right form"})
      else
        reraise e, __STACKTRACE__
      end
  end

  post "/add" do
    p = conn.body_params

    with name when is_binary(name) and name != "" <- p["board"] || {:error, "a board is needed"},
         {:ok, board} <- Access.board(me(conn), name) do
      answer(conn, Graph.add(me(conn), board, p))
    else
      error -> answer(conn, error)
    end
  end

  post("/forget", do: answer(conn, Graph.forget(me(conn), to_string(conn.body_params["board"]), conn.body_params)))

  post "/recall" do
    p = conn.body_params

    if is_binary(p["query"]),
      do:
        answer(
          conn,
          Graph.recall(me(conn), p["query"],
            boards: p["boards"],
            visibility: p["visibility"],
            limit: p["limit"],
            per_document: p["per_document"],
            ranking: p["ranking"]
          )
        ),
      else: answer(conn, {:error, "a query is needed"})
  end

  # what is so, what is expected, and what was learned (`Graphboard.World`)
  post("/observe", do: on(conn, &World.observe(me(conn), &1, List.wrap(conn.body_params["seen"]))))
  post("/rules", do: on(conn, &World.rule(me(conn), &1, conn.body_params["rule"])))
  post("/learn", do: on(conn, &World.learn(me(conn), &1)))
  post("/score", do: on(conn, &World.score(me(conn), &1)))

  # who says what, and what is believed (`Graphboard.Belief`)
  post("/state", do: on(conn, &Belief.state(me(conn), &1, List.wrap(conn.body_params["said"]))))

  post("/believed",
    do: on(conn, &Belief.of(me(conn), &1, conn.body_params["thing"], conn.body_params["property"], conn.body_params))
  )

  post("/belief", do: on(conn, &Belief.rule(me(conn), &1, conn.body_params)))
  post("/sources", do: on(conn, &Belief.sources(me(conn), &1)))
  post("/trust", do: on(conn, &Belief.trust(me(conn), &1, conn.body_params["who"], conn.body_params["trust"])))

  post "/expect" do
    p = conn.body_params
    on(conn, &World.expect(me(conn), &1, p["thing"], p["property"], p["value"]))
  end

  post("/expectations", do: on(conn, &Expectation.set(me(conn), &1, conn.body_params["expectation"])))
  post("/standing", do: on(conn, &Expectation.standing(me(conn), &1, conn.body_params["name"])))

  get("/actions", do: on_or_all(conn, &Action.list(me(conn), &1)))
  post("/actions", do: answer(conn, Action.define(me(conn), conn.body_params["action"])))
  post("/allow", do: on(conn, &Action.allow(me(conn), &1, to_string(conn.body_params["action"]), conn.body_params)))

  # an id says which board is meant
  post "/act" do
    p = conn.body_params
    if p["board"], do: on(conn, &Action.act(me(conn), &1, p)), else: answer(conn, Action.act(me(conn), nil, p))
  end

  get "/acts" do
    state = Plug.Conn.fetch_query_params(conn).query_params["state"]
    on_or_all(conn, &Action.acts(me(conn), &1, state))
  end

  post "/decide" do
    p = conn.body_params

    if is_boolean(p["yes"]) and Graph.uuid?(p["act"]),
      do: answer(conn, Action.decide(me(conn), p["act"], p["yes"], p)),
      else: answer(conn, {:error, "it takes the id of an `act`, and `yes` as true or false"})
  end

  post "/named" do
    kinds = conn.body_params["kinds"]

    if kinds == nil or (is_list(kinds) and Enum.all?(kinds, &is_binary/1)),
      do:
        answer(
          conn,
          Graphboard.DB.as(me(conn), fn ->
            %{"named" => Graphboard.Names.in_text(to_string(conn.body_params["text"]), kinds: kinds)}
          end)
        ),
      else: answer(conn, {:error, "`kinds` is a list of names"})
  end

  post("/embeddings", do: on(conn, &Embedding.put(me(conn), &1, conn.body_params)))

  post "/alike" do
    b = conn.body_params
    opts = [boards: b["boards"], kind: b["kind"], kinds: b["kinds"], limit: b["limit"]]
    answer(conn, Embedding.like(me(conn), b, opts))
  end

  post("/neighbours",
    do:
      answer(
        conn,
        Graph.neighbours(me(conn), List.wrap(conn.body_params["ids"]),
          hops: conn.body_params["hops"],
          limit: conn.body_params["limit"],
          links: conn.body_params["links"],
          vocabularies: conn.body_params["vocabularies"],
          way: conn.body_params["way"],
          valid: conn.body_params["valid"]
        )
      )
  )

  post("/view", do: answer(conn, Graph.view(me(conn), conn.body_params["view"] || "about", conn.body_params)))

  post "/gql" do
    with {:ok, rows} <- Graph.gql(me(conn), to_string(conn.body_params["query"]), conn.body_params["params"] || %{}),
         do: answer(conn, {:ok, %{"rows" => rows}}),
         else: (e -> answer(conn, e))
  end

  get "/changes" do
    q = Plug.Conn.fetch_query_params(conn).query_params
    answer(conn, Changes.wait(me(conn), q["after"], number(q["limit"], 500), min(number(q["wait"], 0), 25) * 1000))
  end

  get "/graph" do
    q = Plug.Conn.fetch_query_params(conn).query_params

    answer(
      conn,
      Graph.picture(me(conn),
        boards: if(q["boards"] not in [nil, ""], do: String.split(q["boards"], ",")),
        visibility: if(q["visibility"] not in [nil, ""], do: String.split(q["visibility"], ",")),
        limit: number(q["limit"], 3_000)
      )
    )
  end

  get("/terms", do: answer(conn, Graph.terms(me(conn))))
  get("/vocabularies", do: answer(conn, Vocabulary.list(me(conn))))
  post("/vocabularies", do: answer(conn, Vocabulary.add(me(conn), conn.body_params)))

  post("/keep",
    do:
      answer(
        conn,
        Vocabulary.keep(me(conn), to_string(conn.body_params["board"]), List.wrap(conn.body_params["vocabularies"]))
      )
  )

  get("/vocabularies/:name", do: answer(conn, Ontology.terms(me(conn), name)))
  delete("/vocabularies/:name", do: answer(conn, Ontology.remove(me(conn), name)))
  get("/vocabularies/:name/turtle", do: turtle(conn, name, Export.vocabulary(me(conn), name)))
  get("/boards/:name/turtle", do: turtle(conn, name, Export.board(me(conn), name)))

  get "/boards/:name/json" do
    q = Plug.Conn.fetch_query_params(conn).query_params
    kinds = if q["kinds"] not in [nil, ""], do: String.split(q["kinds"], ",")
    answer(conn, Graph.whole(me(conn), name, limit: number(q["limit"], 10_000), kinds: kinds))
  end

  get "/ontologies" do
    q = Plug.Conn.fetch_query_params(conn).query_params
    answer(conn, {:ok, Ontology.catalog(me(conn), q["q"], q["topic"])})
  end

  get "/ontologies/search" do
    q = Plug.Conn.fetch_query_params(conn).query_params
    answer(conn, Ontology.search(me(conn), q["repository"], q["q"]))
  end

  post "/ontologies/preview" do
    with {:ok, onto} <- Ontology.read(me(conn), conn.body_params),
         do: answer(conn, Ontology.preview(me(conn), onto)),
         else: (e -> answer(conn, e))
  end

  post "/ontologies/take" do
    p = conn.body_params

    with {:ok, onto} <- Ontology.read(me(conn), p),
         :ok <- same(p["hash"], onto["hash"]),
         do: answer(conn, Ontology.take(me(conn), onto, List.wrap(p["terms"]), Map.new(p["names"] || %{}))),
         else: (e -> answer(conn, e))
  end

  get("/boards", do: answer(conn, {:ok, Access.boards(me(conn))}))

  post("/boards",
    do: answer(conn, Access.visible(me(conn), to_string(conn.body_params["board"]), conn.body_params["visibility"]))
  )

  get("/me", do: answer(conn, {:ok, Access.me(me(conn))}))

  post("/access",
    do:
      answer(
        conn,
        Access.grant(me(conn), conn.body_params["board"], conn.body_params["principal"], conn.body_params["level"])
      )
  )

  post("/principals",
    do: answer(conn, Access.principal(me(conn), conn.body_params["name"], conn.body_params["kind"] || "agent"))
  )

  get("/modules", do: answer(conn, Modules.list(me(conn))))
  get("/steps", do: answer(conn, Step.list(me(conn))))
  post("/policies/try", do: on(conn, &Policy.try(me(conn), &1, conn.body_params["policy"])))
  post("/steps", do: answer(conn, Step.add(me(conn), conn.body_params)))
  post("/steps/:name", do: answer(conn, Step.change(me(conn), name, conn.body_params)))
  post("/steps/:name/again", do: answer(conn, Step.again(me(conn), name)))
  delete("/steps/:name", do: answer(conn, Step.remove(me(conn), name)))

  match(_, do: answer(conn, {:error, :not_found}))

  defp me(conn), do: conn.assigns.principal

  # the board that the request names, which has to be there
  defp on(conn, fun) do
    case Enum.find(Access.boards(me(conn)), &(&1["name"] == conn.body_params["board"])) do
      nil -> answer(conn, {:error, :not_found})
      board -> answer(conn, fun.(board["id"]))
    end
  end

  # the board that the address names, or none
  defp on_or_all(conn, fun) do
    case Plug.Conn.fetch_query_params(conn).query_params["board"] do
      name when name in [nil, ""] ->
        answer(conn, fun.(nil))

      name ->
        board = Enum.find(Access.boards(me(conn)), &(&1["name"] == name))
        answer(conn, if(board, do: fun.(board["id"]), else: {:error, :not_found}))
    end
  end

  # what was previewed is what is taken
  defp same(nil, _), do: :ok
  defp same(hash, hash), do: :ok
  defp same(_, _), do: {:error, "the file is not the one that was previewed: preview it again"}

  defp turtle(conn, name, {:ok, text}) do
    file = String.replace(name, ~r/[^A-Za-z0-9_.\-]+/, "-") <> ".ttl"

    conn
    |> put_resp_content_type("text/turtle")
    |> put_resp_header("content-disposition", ~s(attachment; filename="#{file}"))
    |> send_resp(200, text)
  end

  defp turtle(conn, _, error), do: answer(conn, error)

  defp answer(conn, {:ok, :ok}), do: json(conn, 200, %{"ok" => true})
  defp answer(conn, :ok), do: json(conn, 200, %{"ok" => true})
  defp answer(conn, {:ok, value}), do: json(conn, 200, value)
  defp answer(conn, {:error, :forbidden}), do: json(conn, 403, %{"error" => "not allowed"})
  defp answer(conn, {:error, :busy}), do: json(conn, 429, %{"error" => "too much at once with this key"})
  defp answer(conn, {:error, :not_found}), do: json(conn, 404, %{"error" => "not there"})
  defp answer(conn, {:error, why}), do: json(conn, 400, %{"error" => if(is_binary(why), do: why, else: inspect(why))})

  defp json(conn, status, value),
    do: conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode_to_iodata!(value))

  defp number(text, default) do
    case Integer.parse(text || "") do
      {n, ""} when n >= 0 -> n
      _ -> default
    end
  end
end

defmodule Graphboard do
  @moduledoc """
  The graph, its API and its page, as one child of a supervisor:

      {Graphboard,
       url: fn -> System.fetch_env!("GRAPHBOARD_DATABASE_URL") end,
       key: fn -> System.fetch_env!("GRAPHBOARD_OWNER_KEY") end,
       port: 8120}

  Options:

  - `:url` (required), the database, `postgres://USER:PASSWORD@HOST/DATABASE`, as `Graphboard.DB` says;
  - `:key`, the key of the owner. Without one the owner is as the database has them;
  - `:owner` ("owner"), `:port` (8120) and `:bind` (`{127, 0, 0, 1}`);
  - `:embedder_url`, a server with OpenAI's `/v1/embeddings`, for recall by likeness, and `:embedder_model` (`Graphboard.Embedder`);
    `:embedder_wait` (5,000 ms), how long a recall waits at the most for one that says it is well; without one it goes by words and names alone;
  - `:grader_url`, a server with `/v1/rerank`, which reads the first places of a recall once more, `:grader_model`, and `:grader_wait` (2,000 ms), how
    long a recall waits for it at the most (`Graphboard.Grader`);
  - `:passage_chars` (1,200), about how long the passages of a document are that is added from now on;
  - `:time_zone` ("UTC"), such as "Europe/Berlin": where a day begins and ends, for what is due (`Graphboard.Expectation`);
  - `:extract`, for names and links that are found in texts: a list of settings (`Graphboard.Step.Extract.set/1`). Without it nothing is looked for;
  - `:wikipedia`, for questions that an encyclopedia answers: a list of settings (`Graphboard.Step.Wikipedia.set/1`). Without it nothing is looked up;
  - `:companion`, what is beside the graph on the page (`Graphboard.Web.Companion`).

  Give `:url` and `:key` as functions of no arguments, which are called where they are used, so no child specification,
  report of a crash or log holds them. A text given here is put in a function at once, but whatever it came from still has it.

  One of these runs per node, since its processes have fixed names, all of which begin with `Graphboard`. It needs no configuration
  from the host. Phoenix's settings are the node's, and are left as they are: a host that logs at the level `debug` should
  have `text`, `query` and `key` in `config :phoenix, :filter_parameters`.

  Run alone, `Graphboard.Application` starts it with the settings of the environment (`config/runtime.exs`).
  """
  use Supervisor

  def child_spec(opts), do: opts |> hidden() |> super()

  def start_link(opts), do: Supervisor.start_link(__MODULE__, hidden(opts), name: Graphboard.Supervisor)

  @impl true
  def init(opts) do
    opts =
      Keyword.validate!(opts, [
        :url,
        key: nil,
        owner: "owner",
        port: 8120,
        bind: {127, 0, 0, 1},
        companion: nil,
        embedder_url: nil,
        embedder_model: "qwen3-embedding-0.6b",
        embedder_wait: 5_000,
        grader_url: nil,
        grader_model: "grader",
        grader_wait: 2_000,
        extract: nil,
        wikipedia: nil,
        passage_chars: 1_200,
        time_zone: "UTC"
      ])

    opts[:url] || raise ArgumentError, "Graphboard needs the :url of its database"
    Graphboard.Reports.start(if Application.get_env(:graphboard, :alone), do: :all, else: :own)
    # as Phoenix wants them to exist; a host that has set the first keeps its own
    if Application.get_env(:phoenix, :json_library) == nil, do: Application.put_env(:phoenix, :json_library, JSON)

    if Application.get_env(:graphboard, Graphboard.Web.Endpoint) == nil,
      do: Application.put_env(:graphboard, Graphboard.Web.Endpoint, [])

    if opts[:companion], do: Application.put_env(:graphboard, :companion, opts[:companion])

    for k <- [:embedder_wait, :grader_wait, :passage_chars],
        not (is_integer(opts[k]) and opts[k] > 0),
        do: raise(ArgumentError, "#{inspect(k)} is a whole number above 0")

    Graphboard.Embedder.set(opts[:embedder_url], opts[:embedder_model], opts[:embedder_wait])
    Graphboard.Grader.set(opts[:grader_url], opts[:grader_model], opts[:grader_wait])
    Graphboard.Step.Extract.set(opts[:extract])
    Graphboard.Step.Wikipedia.set(opts[:wikipedia])
    Application.put_env(:graphboard, :passage_chars, opts[:passage_chars])
    Application.put_env(:graphboard, :time_zone, opts[:time_zone])

    Supervisor.init(
      [
        {Graphboard.DB, Keyword.take(opts, [:url, :owner, :key])},
        {Phoenix.PubSub, name: Graphboard.PubSub},
        Graphboard.SignIn,
        Graphboard.Changes,
        Graphboard.Glow,
        Graphboard.Index,
        Graphboard.Step.Runner.supervisor(),
        Graphboard.Expectation.Runner,
        Graphboard.Web.Endpoint.child(opts[:port], opts[:bind])
      ],
      strategy: :rest_for_one
    )
  end

  # a report prints a function as its name only
  defp hidden(opts) do
    for {k, v} <- opts, do: {k, if(k in [:url, :key] and is_binary(v), do: fn -> v end, else: v)}
  end
end

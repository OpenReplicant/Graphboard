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
        embedder_model: "qwen3-embedding-0.6b"
      ])

    opts[:url] || raise ArgumentError, "Graphboard needs the :url of its database"
    Graphboard.Reports.start(if Application.get_env(:graphboard, :alone), do: :all, else: :own)
    # as Phoenix wants them to exist; a host that has set the first keeps its own
    if Application.get_env(:phoenix, :json_library) == nil, do: Application.put_env(:phoenix, :json_library, JSON)

    if Application.get_env(:graphboard, Graphboard.Web.Endpoint) == nil,
      do: Application.put_env(:graphboard, Graphboard.Web.Endpoint, [])

    if opts[:companion], do: Application.put_env(:graphboard, :companion, opts[:companion])

    Graphboard.Embedder.set(opts[:embedder_url], opts[:embedder_model])

    Supervisor.init(
      [
        {Graphboard.DB, Keyword.take(opts, [:url, :owner, :key])},
        {Phoenix.PubSub, name: Graphboard.PubSub},
        Graphboard.SignIn,
        Graphboard.Changes,
        Graphboard.Glow,
        Graphboard.Index,
        Graphboard.Step.Runner.supervisor(),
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

defmodule Graphboard.Web.Companion do
  @moduledoc """
  A page of another program beside the graph, such as a chat with an agent. Whoever runs both joins them, with one option:

      {Graphboard, companion: &MyHost.companion/1, url: ...}

  It is a function that is told who looks (`Graphboard.Access.me/1`) and returns `nil`, for nothing beside the graph, or a map:

  | | |
  | --- | --- |
  | `:view`, `:session` | a LiveView, and what its `mount/3` gets as its session |
  | `:title` | what it is called, on the page |
  | `:assets` | a plug that serves its files, under `/companion` |
  | `:script`, `:style` | the names of its script and style there, if it has them. The script puts its LiveView hooks in `window.liveHooks` |

  It takes its colours from the CSS variables that the MCP Apps standard names (`--color-background-primary` and so on), which
  `priv/static/app.css` sets for it. It runs in a process of its own: when that crashes, the graph stays as it is.
  """
  require Logger
  alias Graphboard.Access

  @doc "What is beside the graph for the principal `id`, or `nil`."
  def beside(id) do
    with fun when is_function(fun, 1) <- Application.get_env(:graphboard, :companion),
         %{view: _, session: _, title: _} = given <- fun.(Access.me(id)) do
      Map.merge(%{assets: nil, script: nil, style: nil}, given)
    else
      _ -> nil
    end
  rescue
    e ->
      Logger.error("nothing is shown beside the graph: " <> Exception.message(e))
      nil
  end

  @behaviour Plug
  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{assigns: %{held: %{"principal" => id}}} = conn, _) do
    case beside(id) do
      %{assets: plug} when plug != nil -> plug.call(conn, plug.init([]))
      _ -> conn |> Plug.Conn.send_resp(404, "not there") |> Plug.Conn.halt()
    end
  end
end

defmodule Graphboard.Index do
  @moduledoc """
  Keeps pgGraph's index, which only `Graphboard.Graph.gql/3` reads, close behind the tables: it is made again a little after things
  changed. pgGraph refuses while something is being written; then it is tried again.
  """
  use GenServer
  alias Graphboard.DB

  @after_change 3_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Makes it now, and waits for that."
  def make, do: GenServer.call(__MODULE__, :make, 60_000)

  @impl true
  def init(nil) do
    Phoenix.PubSub.subscribe(Graphboard.PubSub, "changed")
    {:ok, Process.send_after(self(), :make, 0)}
  end

  @impl true
  def handle_info(:changed, nil), do: {:noreply, Process.send_after(self(), :make, @after_change)}
  def handle_info(:changed, timer), do: {:noreply, timer}

  def handle_info(:make, _) do
    if build() == :busy, do: {:noreply, Process.send_after(self(), :make, 500)}, else: {:noreply, nil}
  end

  @impl true
  def handle_call(:make, _, timer) do
    built = Enum.find_value(1..100, :busy, fn _ -> with(:busy <- build(), do: Process.sleep(50) && nil) end)
    {:reply, built, timer}
  end

  defp build do
    [built] = DB.system("select nodes_loaded as nodes, edges_loaded as edges, build_time_ms as ms from graph.build()")
    # the files of those before, which nothing reads any more
    DB.system("select graphboard.index_tidied()")
    built
  rescue
    e in Postgrex.Error -> if e.postgres.code == :lock_not_available, do: :busy, else: reraise(e, __STACKTRACE__)
  end
end

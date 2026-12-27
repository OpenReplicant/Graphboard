defmodule Graphboard.Expectation.Runner do
  @moduledoc """
  Checks the expectations (`Graphboard.Expectation`): those of a board a second after something changed or was observed there, and all when another day has begun. Each
  with the rights of whoever made it. Before that, what was told of a time to come is settled if that has come (`Graphboard.Belief`).
  """
  use GenServer
  require Logger
  alias Graphboard.{Belief, DB, Expectation}

  # what changes together is checked once
  @after_change 1_000
  # for another day, and for what rang no bell
  @sweep 30_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Something was observed, which rings no bell."
  def observed, do: if(pid = Process.whereis(__MODULE__), do: send(pid, :changed))

  @impl true
  def init(nil) do
    Phoenix.PubSub.subscribe(Graphboard.PubSub, "changed")
    # a time zone that there is not stops the start, and says so
    Expectation.today_here()
    # what was told of a time that has come while the server was away is settled at the start
    Process.put(:turned, ~U[2000-01-01 00:00:00Z])
    {:ok, false, {:continue, :sweep}}
  end

  @impl true
  def handle_continue(:sweep, waits), do: handle_info(:sweep, waits)

  # `waits` is whether a look is on its way
  @impl true
  def handle_info(:changed, false) do
    Process.send_after(self(), :look, @after_change)
    {:noreply, true}
  end

  def handle_info(:look, _) do
    look()
    {:noreply, false}
  end

  def handle_info(:sweep, waits) do
    Process.send_after(self(), :sweep, @sweep)
    look()
    {:noreply, waits}
  end

  def handle_info(_, waits), do: {:noreply, waits}

  defp look do
    Process.put(:turned, Belief.turned(Process.get(:turned)))
    today = Expectation.today_here()

    for e <- DB.system("select id, board, by from graphboard.expectations_due($1)", [today]) do
      with {:error, why} when why != :busy <- Expectation.check(e, today),
           do: Logger.warning("expectation #{e["id"]}: #{if is_binary(why), do: why, else: inspect(why)}")
    end
  rescue
    # the database may be away for a moment; the next sweep tries again
    e in [DBConnection.ConnectionError, Postgrex.Error] -> Logger.warning("expectations: #{Exception.message(e)}")
  end
end

defmodule Graphboard.Glow do
  @moduledoc """
  What is active now, told by a program that knows, such as an agent that keeps a picture of what it has in mind, and drawn on the page
  as light: the more active, the stronger.

      Graphboard.Glow.tell(person_id, [{thing_id, 0.8}, {other_id, 0.2}])

  `who` is the id of the principal it is for, or `:all`. That a thing is active says that somebody spoke of it, maybe in private, so
  it goes to nobody who was not named; and a page draws only the things that whoever looks may see.

  The list is all that is active: what was told before and is not in it goes out. It holds, also for a page that is opened later, until
  something else is told for the same `who`, or the process that told it ends. So tell it from a process that stays.
  """
  use GenServer

  @most 200

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec tell(String.t() | :all, [{String.t(), number}]) :: :ok
  def tell(who, things) when is_binary(who) or who == :all do
    things =
      for({id, a} when is_binary(id) and is_number(a) and a > 0 <- things, do: {id, min(a / 1, 1.0)})
      |> Enum.sort_by(&(-elem(&1, 1)))
      |> Enum.uniq_by(&elem(&1, 0))
      |> Enum.take(@most)

    GenServer.call(__MODULE__, {:tell, who, things})
  end

  @doc "The caller, a page of `id`, gets `{Graphboard.Glow, who, things}` at each change, and here what holds now, by `who`."
  def subscribe(id) do
    for who <- [id, :all], do: Phoenix.PubSub.subscribe(Graphboard.PubSub, topic(who))
    GenServer.call(__MODULE__, {:now, [id, :all]})
  end

  defp topic(who), do: "glow:#{who}"

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_call({:tell, who, things}, {pid, _}, told) do
    with {ref, _} <- told[who], do: Process.demonitor(ref, [:flush])
    send_out(who, things)
    {:reply, :ok, if(things == [], do: Map.delete(told, who), else: Map.put(told, who, {Process.monitor(pid), things}))}
  end

  def handle_call({:now, whom}, _from, told),
    do: {:reply, for({who, {_, things}} <- told, who in whom, into: %{}, do: {who, things}), told}

  @impl true
  def handle_info({:DOWN, ref, _, _, _}, told) do
    {ended, told} = Map.split_with(told, fn {_, {r, _}} -> r == ref end)
    for {who, _} <- ended, do: send_out(who, [])
    {:noreply, told}
  end

  defp send_out(who, things), do: Phoenix.PubSub.broadcast(Graphboard.PubSub, topic(who), {__MODULE__, who, things})
end

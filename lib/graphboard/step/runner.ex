defmodule Graphboard.Step.Runner do
  @moduledoc """
  Runs the steps: all at once, each in a task of its own and in the order of the changes of a board. How far a step has read
  moves only when what it was given has been handled, and what it wrote is in the graph; so a crash or a restart loses nothing.
  After an error it stays where it is on that board, and waits longer each time (1, 2, 4 ... seconds, at most 5 minutes); its other boards go on.
  """
  use GenServer
  require Logger
  alias Graphboard.{DB, Graph, Policy, Step}

  @tasks __MODULE__.Tasks
  # what a step is given at once: this many changes, or fewer when they hold this much text. One document is never cut.
  @changes 20
  @text 1_000_000
  # how many are read to find those it wants
  @read 500
  # access that was given, and what another server changed, ring no bell
  @sweep 5_000

  @doc false
  def supervisor do
    children = [{Task.Supervisor, name: @tasks}, __MODULE__]
    # together, so that no task of a runner that is gone goes on beside those of the next
    opts = [strategy: :one_for_all, name: Graphboard.Step.Supervisor]
    %{id: Graphboard.Step.Supervisor, type: :supervisor, start: {Supervisor, :start_link, [children, opts]}}
  end

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Something may be due: look now."
  def look, do: GenServer.cast(__MODULE__, :look)

  @doc "This step was changed: what it was doing is broken off, and done again if it is still to be done."
  def changed(name), do: GenServer.cast(__MODULE__, {:changed, name})

  @impl true
  def init(nil) do
    Phoenix.PubSub.subscribe(Graphboard.PubSub, "changed")

    for {name, module} <- Step.built_in(), do: DB.system("select graphboard.step_made($1, $2)", [name, module.wants()])

    send(self(), :sweep)
    {:ok, %{}}
  end

  @impl true
  def handle_cast(:look, running), do: {:noreply, start(running)}

  def handle_cast({:changed, name}, running) do
    {gone, running} = Map.split_with(running, fn {_, {step, _}} -> step["name"] == name end)

    for {ref, {_, pid}} <- gone do
      Process.demonitor(ref, [:flush])
      Task.Supervisor.terminate_child(@tasks, pid)
    end

    {:noreply, start(running)}
  end

  @impl true
  def handle_info(:changed, running), do: {:noreply, start(running)}
  def handle_info(:look, running), do: {:noreply, start(running)}

  def handle_info(:sweep, running) do
    Process.send_after(self(), :sweep, @sweep)
    {:noreply, start(running)}
  end

  # each time to look again, in seconds
  def handle_info({ref, looks}, running) when is_map_key(running, ref) do
    Process.demonitor(ref, [:flush])
    for wait <- looks, do: Process.send_after(self(), :look, wait * 1000)
    {:noreply, Map.delete(running, ref)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, running) when is_map_key(running, ref) do
    {{step, _}, running} = Map.pop(running, ref)
    # the reason is not shown: it may hold what the step was given
    safely(fn -> failed(step, "it was stopped") end)
    {:noreply, running}
  end

  def handle_info(_, running), do: {:noreply, running}

  # `running` is each task's reference, and its step and process
  defp start(running) do
    busy = Enum.map(running, fn {_, {step, _}} -> step["name"] end)
    due = safely(fn -> DB.system("select * from graphboard.steps_due()") end) || []

    for step <- due, step["name"] not in busy, into: running do
      task = Task.Supervisor.async_nolink(@tasks, fn -> batch(step) end)
      {task.ref, {step, task.pid}}
    end
  end

  # the database may be away for a moment; the next sweep tries again
  defp safely(fun) do
    fun.()
  rescue
    e in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning("steps: #{Exception.message(e)}")
      nil
  end

  # handles the next changes of one board, and says in how many seconds to look again
  defp batch(step) do
    case handle(step) do
      {:ok, nil} ->
        [1]

      {:ok, {{tx, seq}, handled, added}} ->
        DB.system("select graphboard.step_done($1, $2, $3::text::uuid, $4::text::xid8, $5, $6, $7)", [
          step["name"],
          step["round"],
          step["board"],
          tx,
          seq,
          handled,
          added
        ])

        [0]

      {:error, why} ->
        # now for its other boards
        [0, failed(step, why)]
    end
  end

  defp failed(step, why) do
    why = if why == :forbidden, do: "it may not write to the board #{step["board_name"]}", else: why
    why = if is_binary(why), do: why, else: inspect(why)
    Logger.warning("step #{step["name"]}: #{why}")

    [%{"wait" => wait}] =
      DB.system("select graphboard.step_failed($1, $2, $3::text::uuid, $4) as wait", [
        step["name"],
        step["round"],
        step["board"],
        why
      ])

    # none if it was removed or started again meanwhile
    wait || 0
  end

  defp handle(step) do
    with {:ok, {at, changes}} when at != nil <- next(step),
         {:ok, added} <- run(changes, step),
         do: {:ok, {at, length(changes), added}}
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp run([], _step), do: {:ok, 0}

  defp run(changes, step) do
    module = if step["policy"], do: Policy, else: Step.module(step["runs"])

    case module && module.run(changes, step) do
      nil -> {:error, "there is no built-in step #{step["runs"]} here"}
      :ok -> {:ok, 0}
      {:add, what} -> add(what, step)
      {:error, why} -> {:error, why}
    end
  end

  # what a step finds is provisional, unless it says otherwise, and is marked as from this step, whatever it says
  defp add(what, step) do
    mark = fn list -> list |> List.wrap() |> Enum.map(&Map.put_new(&1, "status", "provisional")) end

    what = %{
      "origin" => step["name"],
      "nodes" => mark.(what["nodes"]),
      "edges" => mark.(what["edges"]),
      "documents" => what["documents"]
    }

    with {:ok, n} <- Graph.add(step["principal"], step["board"], what),
         do: {:ok, n["nodes"] + n["edges"] + n["documents"]}
  end

  # as the step's own principal: `{the place after them, those it wants, oldest first}`
  defp next(step) do
    DB.as(step["principal"], fn ->
      """
      select c.tx::text as tx, seq, at, board, op, what, id, by, data, was from graphboard.change c
       where board = $1::text::uuid and (c.tx, seq) > ($2::text::xid8, $3) and c.tx < pg_snapshot_xmin(pg_current_snapshot())
       order by c.tx, seq limit $4 -- c.tx: tx alone is the text, by which 1000 comes before 999
      """
      |> DB.all([step["board"], step["tx"], step["seq"], @read])
      |> marked(step)
      |> Enum.reduce_while({nil, [], 0}, fn {change, wanted?}, {_, taken, text} ->
        at = {change["tx"], change["seq"]}

        if wanted? do
          change = change |> Map.delete("tx") |> with_passages()
          text = text + (change |> Map.get("passages", []) |> Enum.map(&byte_size(&1["text"])) |> Enum.sum())
          taken = [change | taken]
          {if(length(taken) == @changes or text >= @text, do: :halt, else: :cont), {at, taken, text}}
        else
          {:cont, {at, taken, text}}
        end
      end)
      |> then(fn {at, taken, _} -> if at, do: {at, Enum.reverse(taken)} end)
    end)
  end

  # each with whether the step wants it; a policy looks only at what came after it was made
  defp marked(changes, %{"policy" => %{} = policy} = step) do
    met =
      changes
      |> Enum.filter(&(wanted?(&1, step) and DateTime.compare(&1["at"], step["created_at"]) != :lt))
      |> Policy.met(policy)
      |> Map.new(&{&1["seq"], &1})

    for c <- changes, do: {met[c["seq"]] || c, is_map_key(met, c["seq"])}
  end

  defp marked(changes, step), do: for(c <- changes, do: {c, wanted?(c, step)})

  # never what it wrote itself, or it would feed itself
  defp wanted?(change, step) do
    change["by"] != step["principal"] and
      Enum.all?(step["wants"], fn
        {"type", types} -> (change["data"]["type"] || change["data"]["relation"]) in types
        {field, values} -> change[field] in values
      end)
  end

  # the change log leaves text out
  defp with_passages(%{"what" => "document", "op" => op, "id" => id} = change) when op != "removed" do
    sql = "select id, n, head, text from graphboard.passage where document = $1::text::uuid order by n"
    Map.put(change, "passages", DB.all(sql, [id]))
  end

  defp with_passages(change), do: change
end

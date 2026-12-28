defmodule Graphboard.Changes do
  @moduledoc """
  The change stream. Postgres rings (`NOTIFY`) when changes are committed; this process then reads the new ones in order and
  hands them to whoever subscribed, by board. `since/3` reads them again from any place, for a reader that was away.

  A cursor is text, `"tx-seq"`, and each change has its own; `"now"` stands for the end of the stream. The last changes wait for older transactions that are still running, so none is passed over.
  """
  use GenServer
  require Logger
  alias Graphboard.DB

  @most 5_000
  # how many readers of one principal wait at once: each looks when something changes
  @waiting 50

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The caller gets `{Graphboard.Changes, board, changes}`. Ask only for boards that whoever it serves may read."
  def subscribe(board), do: Phoenix.PubSub.subscribe(Graphboard.PubSub, "changes:" <> board)

  @doc "What `principal` may see of what changed after `cursor` (`nil`: from the beginning), and the next cursor."
  def since(principal, cursor \\ nil, most \\ 500) do
    with {:ok, {tx, seq}} <- parse(cursor),
         {:ok, rows} <- DB.as(principal, fn -> read_after(tx, seq, min(most, @most)) end) do
      # each has its own cursor, for a reader who takes them one at a time
      changes = for r <- rows, do: r |> Map.put("cursor", cursor([r], nil)) |> Map.delete("tx")
      {:ok, %{"changes" => changes, "cursor" => cursor(rows, "#{tx}-#{seq}")}}
    end
  end

  # a number that no transaction has had yet is of the server that this database was restored from
  defp read_after(tx, seq, most) do
    with [] <- DB.all(sql(), [tx, seq, most]) do
      if DB.one("select $1::text::xid8 >= pg_snapshot_xmax(pg_current_snapshot()) as ahead", [tx])["ahead"],
        do: {:error, "this cursor is from before a restore: begin again without one, or at \"now\""},
        else: []
    end
  end

  @doc "The cursor from which `since/3` gives all that `principal` may see of what changed at `time` (a `DateTime`) or later."
  def cursor_at(principal, time) do
    # first, so that what is written meanwhile comes after it
    {:ok, %{"cursor" => now}} = since(principal, "now", 0)

    sql =
      "select tx::text as tx, seq - 1 as seq from graphboard.change where at >= $1 order by change.tx, change.seq limit 1"

    with {:ok, first} <- DB.as(principal, fn -> DB.one(sql, [time]) end), do: {:ok, cursor(List.wrap(first), now)}
  end

  @doc "The last changes that `principal` may see, up to `most`, oldest first; with a time, only those from then on."
  def last(principal, from \\ nil, most \\ 500) do
    sql = """
    select seq, at, board, op, what, id, by, data, was from graphboard.change
     where $1::timestamptz is null or at >= $1 order by tx desc, seq desc limit $2
    """

    with {:ok, rows} <- DB.as(principal, fn -> DB.all(sql, [from, min(most, @most)]) end), do: {:ok, Enum.reverse(rows)}
  end

  @doc "One of the places that `principal` has for waiting, for this process until it ends; `nil` when they are all taken."
  def place(principal), do: DB.turn({:wait, principal}, @waiting, 0)

  @doc "As `since/3`; when there is nothing, waits up to `ms` for something."
  def wait(principal, cursor, most, 0), do: since(principal, cursor, most)

  def wait(principal, cursor, most, ms) do
    # in a process of its own, so that whoever asks is left with no subscription and no message
    Task.await(
      Task.async(fn ->
        if place(principal) do
          Phoenix.PubSub.subscribe(Graphboard.PubSub, "boards")
          boards = listen(principal, [])
          wait_until(principal, boards, cursor, most, System.monotonic_time(:millisecond) + ms)
        else
          {:error, :busy}
        end
      end),
      ms + 30_000
    )
  end

  # to the boards that it may read and does not listen to yet; gives all of them
  defp listen(principal, before) do
    now = for board <- Graphboard.Access.boards(principal), do: board["id"]
    for board <- now -- before, do: subscribe(board)
    Enum.uniq(now ++ before)
  end

  # a notice may be of something older than the cursor, so what counts is what is read after it
  defp wait_until(principal, boards, cursor, most, until) do
    case since(principal, cursor, most) do
      {:ok, %{"changes" => []}} = nothing ->
        receive do
          {__MODULE__, :boards} -> wait_until(principal, listen(principal, boards), cursor, most, until)
          {__MODULE__, _, _} -> wait_until(principal, boards, cursor, most, until)
        after
          max(until - System.monotonic_time(:millisecond), 0) -> nothing
        end

      result ->
        result
    end
  end

  @impl true
  def init(nil) do
    {_, _} = Postgrex.Notifications.listen(DB.Notify, "graphboard")

    [%{"tx" => tx, "seq" => seq}] =
      DB.system(
        "select coalesce(max(tx::text::bigint), 0)::text as tx, coalesce(max(seq), 0) as seq from graphboard.change"
      )

    {:ok, %{at: {tx, seq}, timer: nil, boards: MapSet.new()}}
  end

  @impl true
  # many come together when much is written
  def handle_info({:notification, _, _, _, _}, %{timer: nil} = s),
    do: {:noreply, %{s | timer: Process.send_after(self(), :read, 40)}}

  def handle_info({:notification, _, _, _, _}, s), do: {:noreply, s}

  def handle_info(:read, s) do
    read(s)
  rescue
    # Postgres is away for a moment: those who follow are not told that all is over
    e in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.warning("changes are read later: #{Exception.message(e)}")
      {:noreply, %{s | timer: Process.send_after(self(), :read, 1000)}}
  end

  defp read(%{at: {tx, seq}} = s) do
    rows = DB.system(sql(), [tx, seq, @most])

    for {board, changes} <- Enum.group_by(rows, & &1["board"]),
        do:
          Phoenix.PubSub.broadcast(
            Graphboard.PubSub,
            "changes:" <> board,
            {__MODULE__, board, Enum.map(changes, &Map.delete(&1, "tx"))}
          )

    if rows != [], do: Phoenix.PubSub.broadcast(Graphboard.PubSub, "changed", :changed)
    # those who wait listen to the boards that there were when they began
    boards = MapSet.new(rows, & &1["board"])

    if not MapSet.subset?(boards, s.boards),
      do: Phoenix.PubSub.broadcast(Graphboard.PubSub, "boards", {__MODULE__, :boards})

    s = %{s | boards: MapSet.union(s.boards, boards)}
    s = if rows == [], do: s, else: %{s | at: {List.last(rows)["tx"], List.last(rows)["seq"]}}
    # one that waits for an older transaction does not ring again
    [%{"more" => more}] =
      DB.system(
        "select exists (select from graphboard.change where (tx, seq) > ($1::text::xid8, $2)) as more",
        Tuple.to_list(s.at)
      )

    {:noreply, %{s | timer: if(more, do: Process.send_after(self(), :read, 200))}}
  end

  defp sql,
    do:
      "select tx::text as tx, seq, at, board, op, what, id, by, data, was from graphboard.changes($1::text::xid8, $2, $3)"

  defp cursor([], before), do: before
  defp cursor(rows, _), do: List.last(rows)["tx"] <> "-" <> to_string(List.last(rows)["seq"])

  defp parse(nil), do: {:ok, {"0", 0}}

  # what is still being written has a later number, and comes after it
  defp parse("now") do
    [%{"tx" => tx}] = DB.system("select (pg_snapshot_xmin(pg_current_snapshot())::text::bigint - 1)::text as tx")
    {:ok, {tx, 9_223_372_036_854_775_807}}
  end

  defp parse(text) do
    with true <- is_binary(text),
         [tx, seq] <- String.split(text, "-"),
         {n, ""} when n in 0..0xFFFFFFFFFFFFFFFF <- Integer.parse(tx),
         {seq, ""} when seq in 0..0x7FFFFFFFFFFFFFFF <- Integer.parse(seq) do
      {:ok, {tx, seq}}
    else
      _ -> {:error, "not a cursor"}
    end
  end
end

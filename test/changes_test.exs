defmodule Graphboard.ChangesTest do
  use Graphboard.Case, async: true

  test "subscribers get what was committed, in order", %{ann: ann, board: b} do
    Changes.subscribe(b)
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("a"), thing("b")], "edges" => [link("a", "about", "b")]})
    # a change is told once no older transaction is open, and the other tests have theirs
    assert_receive {Changes, ^b, changes}, 10_000
    assert ["node", "node", "edge"] = Enum.map(changes, & &1["what"])
    assert Enum.all?(changes, &(&1["op"] == "added" and &1["by"] == ann["id"]))
    assert %{"name" => "a", "origin" => _} = hd(changes)["data"]
  end

  test "a cursor from before a restore into a new server is refused, not left to wait", %{ann: ann} do
    assert {:error, "this cursor is from before a restore" <> _} = Changes.since(ann["id"], "999999999999-1")
    assert {:error, "this cursor is from before a restore" <> _} = Changes.wait(ann["id"], "999999999999-1", 100, 5000)
  end

  test "what is rolled back is not told", %{ann: ann, board: b} do
    Changes.subscribe(b)
    {:error, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("a"), %{"type" => "NoSuchKind", "key" => "x"}]})
    refute_receive {Changes, ^b, _}, 300
  end

  test "from now on: nothing of before, all of after", %{ann: ann, board: b} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("before")]})

    # once it has been told: until then it counts as still to come
    assert {:ok, %{"changes" => [_]}} = Changes.wait(ann["id"], nil, 100, 5000)
    {:ok, %{"changes" => [], "cursor" => at}} = Changes.since(ann["id"], "now")
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("after")]})
    assert {:ok, %{"changes" => [%{"data" => %{"key" => "after"}}]}} = Changes.wait(ann["id"], at, 100, 5000)
  end

  test "who waits is told of a board that was made meanwhile", %{ann: ann} do
    {:ok, %{"cursor" => at}} = Changes.since(ann["id"], "now")
    waits = Task.async(fn -> Changes.wait(ann["id"], at, 100, 20_000) end)
    # it is listening by then
    Process.sleep(300)
    {:ok, id} = Access.board(ann["id"], "made-#{System.unique_integer([:positive])}")
    {:ok, _} = Graph.add(ann["id"], id, %{"nodes" => [thing("first")]})
    assert {:ok, %{"changes" => [%{"data" => %{"key" => "first"}}]}} = Task.await(waits, 10_000)
  end

  test "a change of an older transaction that ends late is not passed over", %{ann: ann, board: b} do
    Changes.subscribe(b)
    {:ok, %{"cursor" => before}} = Changes.since(ann["id"], nil, 5000)
    test = self()

    insert = fn key ->
      DB.all(
        "insert into graphboard.node (board, type, key, name, origin) values ($1::text::uuid, 'Thing', $2, $2, 't')",
        [b, key]
      )
    end

    slow =
      Task.async(fn ->
        DB.as(ann["id"], fn ->
          insert.("slow")
          send(test, :written)
          receive(do: (:end -> :ok))
        end)
      end)

    assert_receive :written, 2000
    {:ok, _} = DB.as(ann["id"], fn -> insert.("quick") end)
    # the quick one is committed, but it waits: whoever took it now would pass over the slow one
    {:ok, %{"changes" => now, "cursor" => cursor}} = Changes.since(ann["id"], before)
    send(slow.pid, :end)
    Task.await(slow)
    # another test's transaction may still be running, and holds these back a moment
    later =
      Enum.find_value(1..50, fn _ ->
        {:ok, %{"changes" => c}} = Changes.since(ann["id"], cursor)
        if(length(now ++ c) >= 2, do: c, else: Process.sleep(50) && nil)
      end)

    assert ["slow", "quick"] = Enum.map(now ++ later, & &1["data"]["key"])
    assert ["slow", "quick"] = told(b, 2)
  end

  defp told(_, n) when n <= 0, do: []

  defp told(b, n) do
    assert_receive {Changes, ^b, changes}, 3000
    keys = Enum.map(changes, & &1["data"]["key"])
    keys ++ told(b, n - length(keys))
  end
end

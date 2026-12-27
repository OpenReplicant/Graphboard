defmodule Graphboard.EmbeddingTest do
  use Graphboard.Case, async: false
  alias Graphboard.Embedding

  setup c do
    {:ok, _} = Graph.add(c.ann["id"], c.board, %{"nodes" => Enum.map(~w(kettle cat bell), &thing/1)})
    {:ok, model: "joint#{c.n}"}
  end

  defp put(c, vectors, more \\ %{}) do
    vectors = for {key, vector} <- vectors, do: %{"thing" => ["Thing", key], "vector" => vector}
    Embedding.put(c.ann["id"], c.board, Map.merge(%{"model" => c.model, "vectors" => vectors}, more))
  end

  defp like(c, vector, opts \\ [], who \\ nil) do
    with {:ok, %{"things" => things}} <-
           Embedding.like((who || c.ann)["id"], %{"model" => c.model, "vector" => vector}, opts),
         do: Enum.map(things, & &1["key"])
  end

  test "a sound is told by the words that are near it, and next time by itself", c do
    assert {:ok, %{"kept" => 3}} = put(c, [{"kettle", [1, 0, 0]}, {"cat", [0, 1, 0]}, {"bell", [0, 0, 1]}])
    assert like(c, [0.6, 0.5, 0]) == ~w(kettle cat bell)
    assert {:ok, %{"kept" => 1}} = put(c, [{"cat", [0.6, 0.5, 0]}], %{"kind" => "sound"})
    # each thing once, by the nearest of its vectors
    assert like(c, [0.6, 0.5, 0]) == ~w(cat kettle bell)
    assert like(c, [0.6, 0.5, 0], kind: "sound") == ["cat"]
    assert like(c, [0.6, 0.5, 0], kinds: ["Person"]) == []
    # the same again takes its place
    {:ok, _} = put(c, [{"kettle", [0, 0, 1]}])
    assert "kettle" in Enum.take(like(c, [0, 0, 1]), 2)
  end

  test "those of two models are never compared, and one model has one size", c do
    {:ok, _} = put(c, [{"kettle", [1, 0, 0]}])
    {:ok, _} = put(c, [{"cat", [1, 0, 0]}], %{"model" => c.model <> "b"})
    assert like(c, [1, 0, 0]) == ["kettle"]
    assert {:error, "the vectors of" <> _} = put(c, [{"cat", [1, 0]}])
    assert {:error, "the vectors of" <> _} = like(c, [1, 0])
    assert {:error, "there are no" <> _} = Embedding.like(c.ann["id"], %{"model" => "none", "vector" => [1]}, [])
    assert {:error, _} = put(c, [{"cat", [1, 0, 0]}], %{"model" => "x' or true --"})
    assert {:error, "each vector" <> _} = put(c, [{"cat", [1, "0", 0]}])
    assert {:error, "not there" <> _} = put(c, [{"nobody", [1, 0, 0]}])
  end

  test "nobody sees or changes what they may not", c do
    {:ok, _} = put(c, [{"kettle", [1, 0, 0]}])
    assert like(c, [1, 0, 0], [], c.bob) == []

    assert {:error, _} =
             Embedding.put(c.bob["id"], c.board, %{
               "model" => c.model,
               "vectors" => [%{"thing" => ["Thing", "cat"], "vector" => [1, 0, 0]}]
             })
  end

  test "with many the index is used, and it finds what is as near", c do
    keys = for i <- 1..300, do: "t#{i}"
    {:ok, _} = Graph.add(c.ann["id"], c.board, %{"nodes" => Enum.map(keys, &thing/1)})
    {:ok, _} = put(c, for({k, i} <- Enum.with_index(keys, 1), do: {k, [:math.cos(i / 200), :math.sin(i / 200), 0.1]}))
    v = JSON.encode!([:math.cos(0.5), :math.sin(0.5), 0.1])

    {:ok, {plan, by_index, each}} =
      DB.as(c.ann["id"], fn ->
        each = Embedding.near(:node, v, c.model, 10)
        DB.all("select set_config('enable_seqscan', 'off', true), set_config('enable_sort', 'off', true)")
        index = "embedding_node_" <> (:crypto.hash(:md5, c.model) |> Base.encode16(case: :lower) |> String.slice(0, 12))
        found = Embedding.near(:node, v, c.model, 10, few: 0)
        {DB.one("select pg_stat_get_xact_numscans('graphboard.#{index}'::regclass) as n")["n"], found, each}
      end)

    assert plan > 0
    # an index may take one that is as near for another
    assert length(by_index) == 10 and Enum.uniq(by_index) == by_index
    assert_in_delta List.last(by_index)["far"], List.last(each)["far"], 0.001
  end
end

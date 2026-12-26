defmodule Graphboard.GraderTest do
  # not beside the others: it sets the grader for all
  use Graphboard.Case, async: false
  alias Graphboard.Grader

  setup c do
    on_exit(fn -> Grader.set(nil, nil) end)
    texts = for i <- 1..4, do: {"d#{i}", String.duplicate("quokka ", 5 - i) <> "number #{i}"}
    documents = for {uri, text} <- texts, do: %{"uri" => uri, "text" => text}
    {:ok, _} = Graph.add(c.ann["id"], c.board, %{"documents" => documents})
    :ok
  end

  defp uris(c, ranking, opts \\ []) do
    opts = [boards: ["anns#{c.n}"], ranking: ranking] ++ opts
    {:ok, %{"passages" => passages}} = Graph.recall(c.ann["id"], "quokka", opts)
    Enum.map(passages, & &1["uri"])
  end

  # grades by the number that a passage ends with, and gives them back in another order than it was asked
  defp grader(grade, wait \\ 2_000) do
    test = self()

    url =
      serve(fn body, _ ->
        # its health is asked with no body
        if body["documents"], do: send(test, {:graded, body["query"], length(body["documents"])})

        results =
          for {text, i} <- Enum.with_index(body["documents"] || []),
              do: %{"index" => i, "relevance_score" => grade.(text |> String.last() |> String.to_integer())}

        {200, %{"results" => Enum.reverse(results)}}
      end)

    Grader.set(url <> "/v1/", "m", wait)
  end

  test "the first places are read once more, and their order is joined with the grader's", c do
    own = uris(c, %{})
    assert Enum.sort(own) == ["d1", "d2", "d3", "d4"]
    grader(& &1)

    # nobody asked for it
    assert uris(c, %{}) == own
    refute_received {:graded, _, _}

    # the grader likes the last best: with a small k it is one of the first two, beside the one that was first
    joined = uris(c, %{"graded" => 4, "graded_k" => 1})
    assert Enum.sort(joined) == Enum.sort(own)
    assert_received {:graded, "quokka", 4}

    # only the first two are graded, and what comes after them stays where it is; a limit cuts after the grading
    assert Enum.drop(uris(c, %{"graded" => 2}), 2) == Enum.drop(own, 2)
    assert_received {:graded, "quokka", 2}
    assert length(uris(c, %{"graded" => 4}, limit: 1)) == 1
    assert_received {:graded, "quokka", 4}
  end

  test "where both agree the order stays, and what the grader puts first moves up", c do
    own = uris(c, %{})
    place = own |> Enum.with_index() |> Map.new(fn {uri, i} -> {uri |> String.last() |> String.to_integer(), i} end)
    grader(&(-place[&1]))
    assert uris(c, %{"graded" => 4}) == own

    # the third is the grader's first, and the first its last
    grader(&%{2 => 9, 1 => 5, 3 => 4, 0 => 1}[place[&1]])
    assert hd(uris(c, %{"graded" => 4})) == Enum.at(own, 2)
  end

  test "without a grader that answers well and in time the order stays", c do
    own = uris(c, %{})
    Grader.set("http://127.0.0.1:1", "m")
    assert uris(c, %{"graded" => 4}) == own
    grader(fn _ -> nil end)
    assert uris(c, %{"graded" => 4}) == own
    grader(fn i -> Process.sleep(400) && i end, 100)
    assert uris(c, %{"graded" => 4}, limit: 2) == Enum.take(own, 2)
    assert {:error, "ranking" <> _} = Graph.recall(c.ann["id"], "quokka", ranking: %{"graded" => 101})
    assert {:error, "ranking" <> _} = Graph.recall(c.ann["id"], "quokka", ranking: %{"graded" => 1.5})
  end
end

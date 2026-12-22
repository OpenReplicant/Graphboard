defmodule Graphboard.Load do
  @moduledoc """
  Reads sources into the graph of a running Graphboard, over its API, from wherever the files are:

      bin/graphboard-load http://127.0.0.1:8120 git DIR Cascode https://github.com/OpenReplicant/Cascode
      bin/graphboard-load http://127.0.0.1:8120 decisions DIR/DECISIONS.md substrate https://github.com/OpenReplicant/Substrate/blob/main/DECISIONS.md
      bin/graphboard-load http://127.0.0.1:8120 ledger FILE assistant

  The key is in `GRAPHBOARD_KEY`. `git` and `decisions` go to the board `projects`, `ledger` to `conversations`; `GRAPHBOARD_BOARD`
  names another. Read again as often as you like: only what is new changes anything.
  """
  alias Graphboard.Source

  # a source is a module with the behaviour `Graphboard.Source`, and a line here
  @sources %{"git" => Source.Git, "decisions" => Source.Decisions, "ledger" => Source.Ledger}

  def main([url, name | args]) do
    source = Map.fetch!(@sources, name)
    data = args |> source.read() |> Map.put("board", System.get_env("GRAPHBOARD_BOARD", source.board()))
    key = System.fetch_env!("GRAPHBOARD_KEY")
    {:ok, _} = Application.ensure_all_started(:inets)

    # things first, then the links between them, then the words
    for part <- parts(data), reduce: %{} do
      sum -> Map.merge(sum, post(url, key, part), fn _, a, b -> if is_integer(a), do: a + b, else: a ++ b end)
    end
    |> then(
      &IO.puts(
        "#{name}: #{&1["nodes"]} things, #{&1["edges"]} links, #{&1["documents"]} documents new or changed; #{length(&1["missing"])} ends of links missing"
      )
    )
  end

  defp parts(data) do
    rest = Map.drop(data, ["nodes", "edges", "documents"])

    for k <- ["nodes", "edges", "documents"],
        part <- Enum.chunk_every(data[k] || [], if(k == "documents", do: 50, else: 2_000)),
        do: Map.put(rest, k, part)
  end

  defp post(url, key, body) do
    request = {~c"#{url}/api/add", [{~c"authorization", ~c"Bearer #{key}"}], ~c"application/json", JSON.encode!(body)}

    case :httpc.request(:post, request, [timeout: 120_000], body_format: :binary) do
      {:ok, {{_, 200, _}, _, body}} -> JSON.decode!(body)
      {:ok, {{_, status, _}, _, body}} -> raise "#{status}: #{body}"
      {:error, why} -> raise "no answer from #{url}: #{inspect(why)}"
    end
  end
end

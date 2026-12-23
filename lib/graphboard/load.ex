defmodule Graphboard.Load do
  @moduledoc """
  Reads sources into the graph of a running Graphboard, over its API, from wherever the files are:

      bin/graphboard-load http://127.0.0.1:8120 git DIR Cascode https://github.com/OpenReplicant/Cascode
      bin/graphboard-load http://127.0.0.1:8120 decisions DIR/DECISIONS.md substrate https://github.com/OpenReplicant/Substrate/blob/main/DECISIONS.md
      bin/graphboard-load http://127.0.0.1:8120 ledger FILE assistant Pete
      bin/graphboard-load http://127.0.0.1:8120 folder DIR office
      bin/graphboard-load http://127.0.0.1:8120 sysml model.json

  The key is in `GRAPHBOARD_KEY`. `git` and `decisions` go to the board `projects`, `ledger` to `conversations`, `folder` to `papers`,
  `sysml` to `systems`;
  `GRAPHBOARD_BOARD` names another. Read again as often as you like: only what is new changes anything. What has gone from a folder or
  a model is forgotten, and so is an answer in a ledger that was called bad.
  """
  alias Graphboard.Source

  # a source is a module with the behaviour `Graphboard.Source`, and a line here
  @sources %{
    "git" => Source.Git,
    "decisions" => Source.Decisions,
    "ledger" => Source.Ledger,
    "folder" => Source.Folder,
    "sysml" => Source.SysML
  }

  def main([url, name | args]) do
    source = Map.fetch!(@sources, name)
    key = System.fetch_env!("GRAPHBOARD_KEY")
    board = System.get_env("GRAPHBOARD_BOARD", source.board())
    {more, data} = args |> source.read() |> Map.put("board", board) |> Map.split(["say", "under", "forget"])
    {:ok, _} = Application.ensure_all_started(:inets)

    # things first, then the links between them, then the words
    for part <- parts(data), reduce: %{"nodes" => 0, "edges" => 0, "documents" => 0, "missing" => []} do
      sum ->
        Map.merge(sum, ask(url, key, "/api/add", part), fn _, a, b -> if is_integer(a), do: a + b, else: a ++ b end)
    end
    |> then(
      &IO.puts(
        "#{name}: #{&1["nodes"]} things, #{&1["edges"]} links, #{&1["documents"]} documents new or changed; #{length(&1["missing"])} ends of links missing"
      )
    )

    if more["under"], do: forget(url, key, board, more["under"], data)

    # what a source names itself: a ledger says that an answer was bad, and what it leaves out may be from elsewhere
    if (more["forget"] || %{})["documents"] not in [nil, []],
      do: ask(url, key, "/api/forget", Map.put(more["forget"], "board", board))

    Enum.each(more["say"] || [], &IO.puts/1)
  end

  # what this source gave before, under this name, and no longer gives
  defp forget(url, key, board, under, data) do
    here = MapSet.new(data["nodes"], &[&1["type"], &1["key"]])
    linked = MapSet.new(data["edges"], &{&1["source"], &1["relation"], &1["target"]})
    most = 20_000

    %{"nodes" => there, "edges" => links} =
      ask(url, key, "/api/graph?limit=#{most}&boards=#{URI.encode_www_form(board)}")

    if length(there) == most, do: raise("there are too many things on #{board} to see what has gone")

    gone = for %{"type" => t, "key" => k} <- there, String.starts_with?(k, under), [t, k] not in here, do: [t, k]

    # of the links, only those that this source gave: somebody else may have added one
    known = for %{"id" => id, "type" => t, "key" => k} <- there, into: %{}, do: {id, [t, k]}

    loose =
      for %{"source" => a, "target" => b} = l <- links,
          l["origin"] == data["origin"],
          [_, k] <- [known[a]],
          String.starts_with?(k, under),
          {known[a], l["relation"], known[b]} not in linked,
          known[a] not in gone and known[b] not in gone,
          do: l

    if loose != [] do
      ask(url, key, "/api/forget", %{"board" => board, "edges" => Enum.map(loose, & &1["id"])})

      for l <- loose,
          do:
            IO.puts(
              "no longer so, and forgotten: #{Enum.at(known[l["source"]], 1)} #{l["relation"]} #{Enum.at(known[l["target"]], 1)}"
            )
    end

    if gone != [] do
      ask(url, key, "/api/forget", %{"board" => board, "nodes" => gone, "documents" => Enum.map(gone, &List.last/1)})
      for [_, k] <- gone, do: IO.puts("gone, and forgotten: #{k}")
    end
  end

  defp parts(data) do
    rest = Map.drop(data, ["nodes", "edges", "documents"])

    for k <- ["nodes", "edges", "documents"], part <- pieces(k, data[k] || []), do: Map.put(rest, k, part)
  end

  defp pieces("documents", documents) do
    # at most 50, and not much text: each part is one transaction, and while that runs nobody is told what changed
    Enum.chunk_while(
      documents,
      {[], 0},
      fn d, {part, size} ->
        more = byte_size(d["text"])

        if part != [] and (length(part) == 50 or size + more > 100_000),
          do: {:cont, Enum.reverse(part), {[d], more}},
          else: {:cont, {[d | part], size + more}}
      end,
      fn
        {[], _} -> {:cont, nil}
        {part, _} -> {:cont, Enum.reverse(part), nil}
      end
    )
  end

  defp pieces(_, all), do: Enum.chunk_every(all, 2_000)

  defp ask(url, key, path, body \\ nil) do
    head = {~c"#{url}#{path}", [{~c"authorization", ~c"Bearer #{key}"}]}

    {method, request} =
      if body,
        do: {:post, Tuple.insert_at(Tuple.insert_at(head, 2, ~c"application/json"), 3, JSON.encode!(body))},
        else: {:get, head}

    case :httpc.request(method, request, [timeout: 300_000], body_format: :binary) do
      {:ok, {{_, 200, _}, _, body}} -> JSON.decode!(body)
      {:ok, {{_, status, _}, _, body}} -> raise "#{status}: #{body}"
      {:error, why} -> raise "no answer from #{url}: #{inspect(why)}"
    end
  end
end

defmodule Graphboard.Load do
  @moduledoc """
  Reads sources into the graph of a running Graphboard, over its API, from wherever the files are:

      bin/graphboard-load http://127.0.0.1:8120 git DIR Cascode https://github.com/OpenReplicant/Cascode
      bin/graphboard-load http://127.0.0.1:8120 decisions DIR/DECISIONS.md substrate https://github.com/OpenReplicant/Substrate/blob/main/DECISIONS.md
      bin/graphboard-load http://127.0.0.1:8120 ledger FILE assistant Ann
      bin/graphboard-load http://127.0.0.1:8120 folder DIR office
      bin/graphboard-load http://127.0.0.1:8120 sysml model.json
      bin/graphboard-load http://127.0.0.1:8120 rdf data.ttl
      bin/graphboard-load http://127.0.0.1:8120 catalog DIR/catalog-info.yaml
      bin/graphboard-load http://127.0.0.1:8120 bpmn process.bpmn
      bin/graphboard-load http://127.0.0.1:8120 openapi openapi.yaml billing
      bin/graphboard-load http://127.0.0.1:8120 research hopper.json
      bin/graphboard-load http://127.0.0.1:8120 wordnet english-wordnet-2026-json.zip food
      bin/graphboard-load http://127.0.0.1:8120 watch folder DIR office

  The key is in `GRAPHBOARD_KEY`. `git` and `decisions` go to the board `projects`, `ledger` to `conversations`, `folder` to `papers`,
  `sysml` to `systems`, `research` to `research`, `wordnet` to `words`;
  `rdf` goes to `data`; `GRAPHBOARD_BOARD` names another. `catalog`, `bpmn` and `openapi` go to `systems`. A second word after the file of `rdf`, `catalog`, `bpmn` or `openapi` is the name under which
  what it says is kept, else the file's. Read again as often as you like: only what is new changes anything. What has gone from a folder or
  a model is forgotten, and so is an answer in a ledger that was called bad. With `watch` it goes on, and takes in what changes
  (`Graphboard.Watch`).
  """
  alias Graphboard.Source

  # a source is a module with the behaviour `Graphboard.Source`, and a line here
  @sources %{
    "git" => Source.Git,
    "decisions" => Source.Decisions,
    "ledger" => Source.Ledger,
    "folder" => Source.Folder,
    "sysml" => Source.SysML,
    "rdf" => Source.RDF,
    "catalog" => Source.Catalog,
    "bpmn" => Source.BPMN,
    "openapi" => Source.OpenAPI,
    "research" => Source.Research,
    "wordnet" => Source.WordNet
  }

  @doc """
  The sources that there are, by name: of each what it says of itself (`about`, `args`; `nil` when it does not), the `board` it
  goes to, and whether it can be watched.
  """
  def sources do
    for {name, source} <- Enum.sort(@sources) do
      Code.ensure_loaded!(source)
      said = fn f -> if function_exported?(source, f, 0), do: apply(source, f, []) end

      %{
        name: name,
        about: said.(:about),
        args: said.(:args),
        board: source.board(),
        watch: function_exported?(source, :look, 1)
      }
    end
  end

  # the most things of a board that are looked through for what has gone
  @most 100_000

  def main([url, "watch", name | args]) do
    source = Map.fetch!(@sources, name)
    Graphboard.Watch.run(source, args, &give(to(url, source), name, &1, &2))
  end

  def main([url, name | args]) do
    source = Map.fetch!(@sources, name)
    {url, key, _} = to = to(url, source)

    stated =
      if Code.ensure_loaded?(source) and function_exported?(source, :read_with, 2),
        do: source.read_with(args, &ask(url, key, &1)),
        else: source.read(args)

    give(to, name, stated)
  end

  defp to(url, source) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {url, System.fetch_env!("GRAPHBOARD_KEY"), System.get_env("GRAPHBOARD_BOARD", source.board())}
  end

  @doc """
  Gives what a source stated to the graph. With what it stated `before`, when all of that is in the graph, only what is another now is sent,
  and what has gone is known without asking.
  """
  def give({url, key, board}, name, stated, before \\ nil) do
    {more, data} = stated |> Map.put("board", board) |> Map.split(["say", "under", "own", "forget"])

    sent =
      if before,
        do: Map.new(data, fn {k, v} -> {k, if(is_list(v), do: other(v, before[k] || []), else: v)} end),
        else: data

    # things first, then the links between them, then the words
    for part <- parts(sent), reduce: %{"nodes" => 0, "edges" => 0, "documents" => 0, "missing" => []} do
      sum ->
        Map.merge(sum, ask(url, key, "/api/add", part), fn _, a, b -> if is_integer(a), do: a + b, else: a ++ b end)
    end
    |> then(fn sum ->
      # one that is watched is quiet when nothing is new
      if before == nil or Enum.any?(~w(nodes edges documents), &(sum[&1] > 0)),
        do:
          IO.puts(
            "#{name}: #{sum["nodes"]} things, #{sum["edges"]} links, #{sum["documents"]} documents new or changed; #{length(sum["missing"])} ends of links missing"
          )
    end)

    cond do
      before -> forget_since(url, key, board, before, data)
      more["under"] -> forget(url, key, board, more["under"], more["own"], data)
      true -> :ok
    end

    # what a source names itself: a ledger says that an answer was bad, and what it leaves out may be from elsewhere
    if (more["forget"] || %{})["documents"] not in [nil, []],
      do: ask(url, key, "/api/forget", Map.put(more["forget"], "board", board))

    Enum.each(more["say"] || [], &IO.puts/1)
  end

  defp other(now, before) do
    before = MapSet.new(before)
    Enum.reject(now, &(&1 in before))
  end

  defp forget_since(url, key, board, before, data) do
    names = &MapSet.new(&1["nodes"], fn n -> [n["type"], n["key"]] end)
    here = names.(data)
    # an author is not under the folder's name, and somebody else may have named the same one
    gone = for [t, k] <- names.(before), [t, k] not in here, String.starts_with?(k, before["under"] || ""), do: [t, k]
    linked = MapSet.new(data["edges"], &{&1["source"], &1["relation"], &1["target"]})

    loose =
      for %{"source" => a, "relation" => r, "target" => b} <- before["edges"],
          {a, r, b} not in linked and a not in gone and b not in gone,
          do: {a, r, b}

    if loose != [] do
      # a link is forgotten by its id
      %{"nodes" => there, "edges" => links} =
        ask(url, key, "/api/graph?limit=#{@most}&boards=#{URI.encode_www_form(board)}")

      known = for %{"id" => id, "type" => t, "key" => k} <- there, into: %{}, do: {id, [t, k]}
      loose = MapSet.new(loose)

      ids =
        for l <- links,
            l["origin"] == data["origin"],
            {known[l["source"]], l["relation"], known[l["target"]]} in loose,
            do: l["id"]

      if ids != [], do: ask(url, key, "/api/forget", %{"board" => board, "edges" => ids})
    end

    gone(url, key, board, gone)
  end

  # what this source gave before, under this name, and no longer gives. With `own`, only what came in with this origin: its keys say
  # nothing about where they are from
  defp forget(url, key, board, under, own, data) do
    here = MapSet.new(data["nodes"], &[&1["type"], &1["key"]])
    linked = MapSet.new(data["edges"], &{&1["source"], &1["relation"], &1["target"]})

    %{"nodes" => there, "edges" => links} =
      ask(url, key, "/api/graph?limit=#{@most}&boards=#{URI.encode_www_form(board)}")

    if length(there) == @most, do: raise("there are too many things on #{board} to see what has gone")

    gone =
      for %{"type" => t, "key" => k} = n <- there,
          String.starts_with?(k, under),
          [t, k] not in here,
          !own or n["origin"] == data["origin"],
          do: [t, k]

    # of the links, only those that this source gave: somebody else may have added one
    known = for %{"id" => id, "type" => t, "key" => k} <- there, into: %{}, do: {id, [t, k]}

    loose =
      for %{"source" => a, "target" => b} = l <- links,
          l["origin"] == data["origin"],
          [_, k] <- [known[a]],
          # from a thing of this folder, or to one: a person is part of the organisation that a card of it names
          String.starts_with?(k, under) or (known[b] != nil and String.starts_with?(List.last(known[b]), under)),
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

    gone(url, key, board, gone)
  end

  defp gone(_, _, _, []), do: :ok

  defp gone(url, key, board, gone) do
    ask(url, key, "/api/forget", %{"board" => board, "nodes" => gone, "documents" => Enum.map(gone, &List.last/1)})
    {rows, rest} = Enum.split_with(gone, &match?(["Row", _], &1))
    for [_, k] <- rest, do: IO.puts("gone, and forgotten: #{k}")
    if rows != [], do: IO.puts("gone, and forgotten: #{length(rows)} rows")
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

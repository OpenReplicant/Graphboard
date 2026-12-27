defmodule Graphboard.Names do
  @moduledoc """
  The things that a text names, of those that are known: the second of the cheap steps by which the graph is made, and the
  first by which a message lights something up. No model: every run of up to six words is looked up among
  the words for things: names, keys, and the `labels` among their properties.
  """
  alias Graphboard.DB

  @longest 6

  # a name that this many things have says of none of them that it is meant
  @several 4

  @doc """
  Inside `DB.as/2`: the known things named in `text`, each with the words that name it (`said`), its `title` and its board's name
  (`on`), the longest words first. Kinds that are `asked_for`, such as what words can mean, are left out; `kinds: ["LexicalConcept"]` gives only
  those of the kinds that it names, and then all that a word may mean. Of a word like `Cascode#99` or `lib/x.ex` the parts are looked at when the whole is not known.
  """
  def in_text(text, opts \\ []) do
    kinds = opts[:kinds]
    runs = runs(text)
    parts = parts(runs)

    case Enum.uniq(runs ++ Enum.map(parts, &elem(&1, 0))) do
      [] ->
        []

      names ->
        found =
          DB.all(
            """
            select n.id, n.type, n.key, n.name, n.props->>'title' as title, n.board, b.name as on, l.text as said
              from graphboard.label l join graphboard.node n on n.id = l.node join graphboard.board b on b.id = n.board
             where l.text = any($1) and n.status <> 'retired'
               and case when $2::text[] is null then not (select t.asked_for from graphboard.term t where t.name = n.type) else n.type = any($2) end
             order by length(l.text) desc, n.name, n.id limit 500
            """,
            [names, kinds]
          )

        whole = found |> MapSet.new(& &1["said"]) |> MapSet.intersection(MapSet.new(runs))
        # said by itself, or as a part of something that is not known as a whole
        meant =
          MapSet.union(MapSet.new(runs), for({part, run} <- parts, run not in whole, into: MapSet.new(), do: part))

        times = Enum.frequencies_by(found, & &1["said"])

        found
        |> Enum.filter(&(&1["said"] in meant and (kinds != nil or times[&1["said"]] < @several)))
        |> Enum.uniq_by(& &1["id"])
        |> Enum.take(100)
    end
  end

  @doc "Whether `text` has one of these words for a thing, which are in small letters as in `label`."
  def has?(text, words) do
    runs = runs(text)
    Enum.any?(runs, &(&1 in words)) or Enum.any?(parts(runs), &(elem(&1, 0) in words))
  end

  defp parts(runs) do
    for run <- runs,
        part <- String.split(run, ["#", "/", ":", "@"]),
        part != run,
        String.length(part) >= 3,
        not String.contains?(run, " "),
        do: {part, run}
  end

  @doc false
  # words keep what joins names: S-340, Cascode#44, lib/graphboard/db.ex, gpt-4.1, jane@example.org
  def runs(text) do
    words =
      ~r/[\p{L}\p{N}][\p{L}\p{N}_\-#\/.:@]*/u
      |> Regex.scan(String.slice(text, 0, 20_000))
      |> Enum.map(fn [w] -> w |> String.trim_trailing(".") |> String.trim_trailing(":") |> String.downcase() end)

    count = length(words)
    tuple = List.to_tuple(words)

    for(
      i <- 0..(count - 1)//1,
      n <- 1..@longest,
      i + n <= count,
      do: Enum.map_join(i..(i + n - 1), " ", &elem(tuple, &1))
    )
    |> Enum.filter(&(String.length(&1) >= 3))
    |> Enum.uniq()
  end
end

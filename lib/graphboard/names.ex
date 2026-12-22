defmodule Graphboard.Names do
  @moduledoc """
  The things that a text names, of those that are known: the second of the cheap steps by which the graph is made, and the
  first by which a message lights something up. No model: every run of up to six words is looked up among names and keys.
  """
  alias Graphboard.DB

  @longest 6

  @doc "Inside `DB.as/2`: the known things named in `text`, each with the words that name it, longest names first."
  def in_text(text) do
    case runs(text) do
      [] ->
        []

      runs ->
        DB.all(
          """
          select n.id, n.type, n.key, n.name, n.board, case when lower(n.name) = any($1) then lower(n.name) else lower(n.key) end as said
            from graphboard.node n where (lower(n.name) = any($1) or lower(n.key) = any($1)) and n.status <> 'retired'
           order by length(n.name) desc, n.name limit 100
          """,
          [runs]
        )
    end
  end

  @doc false
  # words keep what joins names: S-340, Cascode#44, lib/graphboard/db.ex, gpt-4.1
  def runs(text) do
    words =
      ~r/[\p{L}\p{N}][\p{L}\p{N}_\-#\/.:]*/u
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

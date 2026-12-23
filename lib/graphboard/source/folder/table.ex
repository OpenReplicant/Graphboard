defmodule Graphboard.Source.Folder.Table do
  @moduledoc """
  A table of a spreadsheet as things: the `Table`, part of its file, and each `Row`, part of its table, with what is in its `cells` by the names of
  the columns. No model: what a table is about is read from its own first lines and from which values are each there once.

  - **The columns' names** are in the first row that is nearly full, all words, and none of them twice. What stands above it is kept as text. Where
    there is no such row the columns are called A, B, C.
  - **A row is known by** the column that numbers the rows ("Invoice No", "ID"), or else by the first column if it has words that are each there
    once. Then a row that moves is the same row. Without such a column it is known by its place, and a row put in above it makes all below it other rows.
  - **Between tables of one folder**: where "Quote No" in the invoices has a number that is a row's own in the quotes, the invoice `refers_to` that quote.
    This is found, not stated, so it is `provisional`.
  """

  # words that say that a column has numbers for what the rest of its name says
  @numbering ~w(id ids no nos nr num number ref reference code key #)
  # how many rows stand together as text
  @together 20

  @doc "One table, from `{number, %{column => value}}`: at most `most` rows of it."
  def new(key, name, rows, most) do
    {above, header, rows} = header(rows)
    {taken, left} = Enum.split(rows, most)
    columns = columns(header, taken)
    by = known_by(columns, taken, name)
    names = for {i, column} <- columns, into: %{}, do: {i, column}

    {rows, _} =
      Enum.map_reduce(taken, %{}, fn {n, cells}, seen ->
        id = by && cells[by] && words(cells[by])
        times = Map.get(seen, id, 0) + 1

        own =
          cond do
            id == nil -> "row #{n}"
            times > 1 -> "#{id} (#{times})"
            true -> id
          end

        row = %{
          n: n,
          key: "#{key}!#{String.slice(own, 0, 200)}",
          id: id,
          name: named(own, id, name),
          title: title(cells, by),
          cells: for({i, column} <- columns, {:ok, v} <- [Map.fetch(cells, i)], into: %{}, do: {column, v})
        }

        {row, Map.put(seen, id, times)}
      end)

    %{
      key: key,
      name: name,
      above: Enum.map(above, fn {_, cells} -> cells |> in_order() |> Enum.map_join(" | ", &words/1) end),
      columns: Enum.map(columns, &elem(&1, 1)),
      by: names[by],
      rows: rows,
      left: length(left)
    }
  end

  @doc "What stands for a table in the graph: `{things, links, document}`."
  def stated(t, file) do
    table = %{
      "type" => "Table",
      "key" => t.key,
      "name" => t.name,
      "props" => %{"columns" => t.columns, "rows" => length(t.rows), "known_by" => t.by}
    }

    rows =
      for r <- t.rows,
          do: %{"type" => "Row", "key" => r.key, "name" => r.name, "props" => %{"title" => r.title, "cells" => r.cells}}

    part = &%{"source" => [&1, &2], "relation" => "part_of", "target" => &3}
    links = [part.("Table", t.key, ["Paper", file.key]) | for(r <- t.rows, do: part.("Row", r.key, ["Table", t.key]))]

    document = %{
      "uri" => t.key,
      "title" => if(t.name == file.words, do: t.name, else: "#{file.words}: #{t.name}"),
      "text" => text(t),
      "about" => ["Table", t.key]
    }

    {[table | rows], links, document}
  end

  @doc "The links between rows of these tables, by the numbers that one has of another."
  def between(tables) do
    # what the rows of a table are, in one word: "quote" for one with "Quote No", or for "Quotes" with "ID"
    known =
      for t <- tables, t.by do
        {t.key, base(t.by) || one(t.name), for(r <- t.rows, r.id, uniq: true, into: %{}, do: {r.id, r.key})}
      end

    for t <- tables,
        column <- t.columns,
        column != t.by,
        base = base(column) || :none,
        others = for({key, ^base, ids} <- known, key != t.key, do: ids),
        others != [],
        r <- t.rows,
        value = r.cells[column],
        value != nil,
        # where two tables have it, nothing says which is meant
        [other] <- [for(ids <- others, key = ids[words(value)], do: key)],
        uniq: true,
        do: %{
          "source" => ["Row", r.key],
          "relation" => "refers_to",
          "target" => ["Row", other],
          "props" => %{"by" => column},
          "status" => "provisional"
        }
  end

  defp header(rows) do
    start = Enum.take(rows, 30)
    most = start |> Enum.map(&map_size(elem(&1, 1))) |> Enum.max(fn -> 0 end)

    header? = fn {_, cells} ->
      values = Map.values(cells)

      map_size(cells) >= 0.6 * most and Enum.all?(values, &word?/1) and
        length(Enum.uniq_by(values, &String.downcase/1)) == length(values)
    end

    case Enum.find_index(start, header?) do
      nil -> {[], %{}, rows}
      i -> {Enum.take(rows, i), rows |> Enum.at(i) |> elem(1), Enum.drop(rows, i + 1)}
    end
  end

  defp word?(v), do: is_binary(v) and v =~ ~r/\p{L}|#/u and not (v =~ ~r/\A\d{4}-\d\d-\d\d/)

  # in order, each `{place, name}`; one that has values and no name is called by its letters
  defp columns(header, rows) do
    there = rows |> Enum.flat_map(&Map.keys(elem(&1, 1))) |> Enum.concat(Map.keys(header)) |> Enum.uniq() |> Enum.sort()

    {columns, _} =
      Enum.map_reduce(there, MapSet.new(), fn i, taken ->
        name = if header[i], do: header[i] |> words() |> String.slice(0, 100), else: letters(i)
        name = if name in taken, do: "#{name} (#{letters(i)})", else: name
        {{i, name}, MapSet.put(taken, name)}
      end)

    columns
  end

  defp letters(i) when i < 26, do: <<?A + i>>
  defp letters(i), do: letters(div(i, 26) - 1) <> letters(rem(i, 26))

  defp known_by(columns, rows, name) do
    own = fn {i, _} ->
      values = for {_, cells} <- rows, {:ok, v} <- [Map.fetch(cells, i)], do: words(v)
      n = length(values)
      # a line of sums has no number, and somebody may have typed one twice
      n > 0 and n >= length(rows) - max(1, div(length(rows), 10)) and
        length(Enum.uniq(values)) >= n - max(1, div(n, 20))
    end

    numbering = for {_, c} = column <- columns, numbering?(c), do: column
    # among several, such as the quote's and the order's in the orders, that of the table itself
    numbering = Enum.sort_by(numbering, fn {_, c} -> base(c) not in [nil, one(name)] end)

    first =
      with [{i, _} = column | _] <- columns,
           true <- Enum.all?(rows, fn {_, c} -> c[i] == nil or word?(c[i]) end),
           do: [column],
           else: (_ -> [])

    with {i, _} <- Enum.find(numbering ++ first, own), do: i
  end

  defp parts(column), do: ~r/#|[\p{L}\p{N}]+/u |> Regex.scan(split(column)) |> List.flatten()

  # "QuoteID" and "quote_id" as "Quote No"
  defp split(column), do: column |> String.replace(~r/(\p{Ll})(\p{Lu})/u, "\\1 \\2") |> String.downcase()
  defp numbering?(column), do: List.last(parts(column)) in @numbering

  # what a column numbers: "quote" for "Quote No" and for "Quote"; nil for "ID"
  defp base(column) do
    case column |> parts() |> Enum.reject(&(&1 in @numbering)) do
      [] -> nil
      parts -> parts |> Enum.join(" ") |> one()
    end
  end

  # one of what a table is called after, as far as an s goes
  defp one(name) do
    name = split(name)

    cond do
      name =~ ~r/ies\z/ -> String.replace_suffix(name, "ies", "y")
      name =~ ~r/[^s]s\z/ -> String.replace_suffix(name, "s", "")
      true -> name
    end
  end

  # "INV-1042" says what it is wherever it is read; "17" does not
  defp named(own, nil, name), do: "#{name} #{own}"
  defp named(own, id, name), do: if(id =~ ~r/\p{L}/u and String.length(id) >= 3, do: own, else: "#{name} #{own}")

  defp title(cells, by) do
    texts = for {i, v} <- Enum.sort(cells), i != by, is_binary(v), v =~ ~r/\p{L}/u, do: words(v)
    if texts != [], do: texts |> Enum.take(3) |> Enum.join(" · ") |> String.slice(0, 120)
  end

  defp in_order(cells), do: cells |> Enum.sort() |> Enum.map(&elem(&1, 1))

  # a row on one line, with the names of its columns, since a passage is read alone
  defp text(t) do
    first = List.wrap(if(t.above != [], do: Enum.join(t.above, "\n"))) ++ ["Columns: #{Enum.join(t.columns, ", ")}."]

    blocks =
      for rows <- Enum.chunk_every(t.rows, @together) do
        lines =
          for r <- rows,
              do: for(c <- t.columns, {:ok, v} <- [Map.fetch(r.cells, c)], do: "#{c}: #{words(v)}") |> Enum.join(" | ")

        "## Rows #{hd(rows).n} to #{List.last(rows).n}\n\n#{Enum.join(lines, "\n")}"
      end

    Enum.join(first ++ blocks, "\n\n")
  end

  defp words(v) when is_binary(v), do: v |> String.replace(~r/\s+/u, " ") |> String.trim()
  defp words(true), do: "yes"
  defp words(false), do: "no"
  defp words(v), do: to_string(v)
end

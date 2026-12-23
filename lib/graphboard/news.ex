defmodule Graphboard.News do
  @moduledoc """
  Changes in words, for a person: who did what, to which things. Told as the one who reads it (`Graphboard.Changes` gives
  only what they may see), and an end of a link that they may not see is said to be so.
  """
  alias Graphboard.{DB, Graph}

  # more of a kind than this, by the same hand with no pause between, is told as a number
  @each 3
  @pause 2_000

  @doc """
  The lines for `changes`, given oldest first, newest first: `%{id, at, by: %{name, kind, me}, said, ids}`. `said` is a list of texts and
  things (`%{id, name, type}`; `id` is `nil` for one that is gone), and for a link its `%{relation}`. `ids` are the things and links it is about.
  """
  def lines(me, changes) do
    changes = Enum.filter(changes, &(&1["what"] in ["node", "edge", "document"]))
    {things, people} = known(me, changes)

    changes
    |> bursts()
    |> Enum.flat_map(fn burst ->
      kinds = Enum.group_by(burst, &{&1["op"], &1["what"]})
      {many, few} = Enum.split_with(burst, &(length(kinds[{&1["op"], &1["what"]}]) > @each))

      sums =
        for {op, all} <- Enum.group_by(many, & &1["op"]),
            do: line(hd(all), people, [op, count(all)], Enum.map(all, & &1["id"]))

      sums ++ for c <- few, do: line(c, people, said(c, things), [c["id"]])
    end)
    |> Enum.reverse()
  end

  defp bursts(changes) do
    Enum.chunk_while(
      changes,
      [],
      fn
        c, [] ->
          {:cont, [c]}

        c, [last | _] = burst ->
          if c["by"] == last["by"] and DateTime.diff(c["at"], last["at"], :millisecond) <= @pause,
            do: {:cont, [c | burst]},
            else: {:cont, Enum.reverse(burst), [c]}
      end,
      fn burst -> {:cont, Enum.reverse(burst), []} end
    )
    |> Enum.reject(&(&1 == []))
  end

  @doc "Whoever made `changes`, by id: `%{name, kind, me}`."
  def people(me, changes) do
    ids = changes |> Enum.map(& &1["by"]) |> Enum.uniq() |> Enum.reject(&is_nil/1)

    {:ok, rows} =
      DB.as(me, fn ->
        DB.all("select id, name, kind from graphboard.principal where id = any($1::text[]::uuid[])", [ids])
      end)

    Map.new(rows, &{&1["id"], %{name: &1["name"], kind: &1["kind"], me: &1["id"] == me}})
  end

  def whose(people, id), do: people[id] || %{name: "somebody", kind: "person", me: false}

  defp line(c, people, said, ids),
    do: %{id: c["seq"], at: c["at"], by: whose(people, c["by"]), said: said, ids: ids}

  defp known(me, changes) do
    ids =
      for %{"what" => what, "id" => id, "data" => d} <- changes,
          x <- if(what == "node", do: [id], else: [d["source"], d["target"], d["about"]]),
          is_binary(x),
          uniq: true,
          do: x

    {:ok, %{"nodes" => nodes}} = Graph.things(me, ids, [])
    {Map.new(nodes, &{&1["id"], %{id: &1["id"], name: &1["name"], type: &1["type"]}}), people(me, changes)}
  end

  # of what was removed the log keeps only the kind
  defp said(%{"what" => "node", "op" => "removed", "data" => d}, _), do: ["removed a", words(d["type"] || "thing")]
  defp said(%{"what" => "edge", "op" => "removed", "data" => d}, _), do: ["removed a link", %{relation: d["relation"]}]
  defp said(%{"what" => "document", "op" => "removed"}, _), do: ["removed a text"]

  defp said(%{"what" => "node", "op" => op, "id" => id, "data" => d}, things),
    do: [
      op,
      things[id] || if(d["name"], do: %{id: nil, name: d["name"], type: d["type"]}, else: "something that is gone")
    ]

  defp said(%{"what" => "edge", "op" => op, "data" => d}, things) do
    [a, b] = for k <- ["source", "target"], do: things[d[k]] || "something that is gone or not yours to see"

    case op do
      "added" -> ["linked", a, "to", b]
      "changed" -> ["changed the link of", a, "to", b]
    end ++ [%{relation: d["relation"]}]
  end

  defp said(%{"what" => "document", "op" => op, "data" => d}, things) do
    title = if d["title"] in [nil, ""], do: d["uri"] || "", else: d["title"]
    title = if String.length(title) > 70, do: String.slice(title, 0, 70) <> "…", else: title
    [op, "the text “#{title}”"] ++ if(t = things[d["about"]], do: ["about", t], else: [])
  end

  # "PullRequest" is a pull request
  defp words(kind), do: kind |> String.replace(~r/(?<=[a-z])(?=[A-Z])/, " ") |> String.downcase()

  defp many("node"), do: "things"
  defp many("edge"), do: "links"
  defp many(_), do: "texts"

  # "12 things, 40 links and 5 texts"
  defp count(all) do
    counts = Enum.frequencies_by(all, & &1["what"])
    parts = for what <- ["node", "edge", "document"], n = counts[what], do: "#{n} #{many(what)}"

    case Enum.split(parts, -1) do
      {[], [one]} -> one
      {some, [last]} -> Enum.join(some, ", ") <> " and " <> last
    end
  end
end

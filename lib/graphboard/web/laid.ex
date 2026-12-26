defmodule Graphboard.Web.Laid do
  @moduledoc """
  A thing and what it is linked to, laid out: in lanes (what leads to it, the thing, where it leads, each kind of link in a box of its own),
  as a web, or in rings. `priv/static/map.js` draws it with G6. The whole graph stays with `priv/static/graph.js`.
  """
  use Phoenix.Component

  @layouts ~w(lanes web rings)
  # of each kind of link in a lane, and in all in a web or in rings: more could not be read
  @each 7
  @most 40

  def layouts, do: @layouts

  attr :open, :map, required: true
  attr :as, :string, required: true
  attr :unlinked, :list, default: [], doc: "the kinds of links that are not shown"

  def map(%{open: open, unlinked: unlinked} = assigns) do
    open = %{
      open
      | links: Enum.reject(open.links, &(elem(&1, 0) in unlinked)),
        edges: Enum.reject(open.edges, &(&1["relation"] in unlinked))
    }

    assigns = assign(assigns, open: open)

    ~H"""
    <div id="laid" role="region" aria-label={"#{@open.node["name"]} and what it is linked to"}>
      <div id="map" phx-hook="Laid" phx-update="ignore" data-thing={@open.node["id"]} data-map={JSON.encode!(data(@open, @as))}></div>
    </div>
    """
  end

  @doc "What map.js is given."
  def data(%{node: node} = open, "lanes") do
    # one that is linked in two ways is shown once, with the first; that box tells the other way too
    {lanes, _} =
      Enum.map_reduce(open.links, MapSet.new([node["id"]]), fn {relation, out?, near}, seen ->
        own = near |> Enum.reject(&(&1["id"] in seen)) |> Enum.take(@each)
        {{relation, out?, length(near), own}, MapSet.union(seen, MapSet.new(own, & &1["id"]))}
      end)

    placed = for {relation, out?, _, own} <- lanes, n <- own, into: %{}, do: {n["id"], {relation, out?}}

    also =
      for {relation, out?, near} <- open.links,
          n <- near,
          placed[n["id"]] not in [nil, {relation, out?}],
          reduce: %{} do
        m -> Map.update(m, n["id"], [said(relation, out?)], &(&1 ++ [said(relation, out?)]))
      end

    lanes = for {_, _, _, [_ | _]} = lane <- lanes, do: lane
    {out, into} = Enum.split_with(lanes, &elem(&1, 1))
    this = %{id: "this", title: words(node["type"]), column: 1}

    %{
      layout: "lanes",
      groups: Enum.map(into, &group/1) ++ [this] ++ Enum.map(out, &group/1),
      parts: [
        part(node, "this") | for({_, _, _, near} = lane <- lanes, n <- near, do: part(n, group(lane).id, also[n["id"]]))
      ],
      links:
        for {relation, out?, _, near} = lane <- lanes do
          names = Enum.map_join(near, ", ", & &1["name"])
          {a, b} = if out?, do: {node["name"], names}, else: {names, node["name"]}
          {from, to} = if out?, do: {node["id"], group(lane).id}, else: {group(lane).id, node["id"]}
          %{from: from, to: to, label: words(relation), title: told(open, a, relation, b)}
        end
    }
  end

  def data(%{node: node} = open, layout) do
    near = open.links |> Enum.flat_map(&elem(&1, 2)) |> Enum.uniq_by(& &1["id"]) |> Enum.take(@most)
    shown = MapSet.new([node | near], & &1["id"])

    %{
      layout: layout,
      groups: [],
      parts: Enum.map([node | near], &part(&1, nil)),
      # one line from one thing to another, with the names of all that lead that way
      links:
        open.edges
        |> Enum.filter(&(&1["source"] != &1["target"] and &1["source"] in shown and &1["target"] in shown))
        |> Enum.group_by(&{&1["source"], &1["target"]}, & &1["relation"])
        |> Enum.sort()
        |> Enum.map(fn {{a, b}, relations} ->
          names = Map.new([node | near], &{&1["id"], &1["name"]})
          relations = relations |> Enum.uniq() |> Enum.sort()

          %{
            from: a,
            to: b,
            label: Enum.map_join(relations, ", ", &words/1),
            title: Enum.map_join(relations, "\n\n", &told(open, names[a], &1, names[b]))
          }
        end)
    }
  end

  # what a link says: the two, what its kind means, and the ontology that the kind is of
  defp told(open, a, relation, b) do
    kind = Map.get(open, :kinds, %{})[relation]

    [
      "#{a}  #{words(relation)}  #{b}",
      kind && kind["about"],
      kind && Enum.join(["ontology: #{kind["vocabulary"]}", kind["iri"]] |> Enum.reject(&is_nil/1), "\n")
    ]
    |> Enum.reject(&(&1 in [nil, false, ""]))
    |> Enum.join("\n")
  end

  defp said(relation, true), do: words(relation)
  defp said(relation, false), do: words(relation) <> " this"

  defp group({relation, out?, count, near}) do
    more = if count > length(near), do: " (#{length(near)} of #{count})", else: ""

    if out?,
      do: %{id: "out:" <> relation, title: words(relation) <> more, column: 2},
      else: %{id: "in:" <> relation, title: words(relation) <> " this" <> more, column: 0}
  end

  defp part(n, group, also \\ nil) do
    about = if also, do: "#{words(n["type"])}; also #{Enum.join(also, ", ")}", else: words(n["type"])
    %{id: n["id"], group: group, title: n["name"], about: about, loose: n["status"] == "provisional"}
  end

  defp words(name),
    do: name |> String.replace("_", " ") |> String.replace(~r/(?<=[a-z])(?=[A-Z])/, " ") |> String.downcase()
end

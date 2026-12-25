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

  def map(assigns) do
    ~H"""
    <div id="laid" role="region" aria-label={"#{@open.node["name"]} and what it is linked to"}>
      <div id="map" phx-hook="Laid" phx-update="ignore" data-thing={@open.node["id"]} data-map={JSON.encode!(data(@open, @as))}></div>
    </div>
    """
  end

  @doc "What map.js is given."
  def data(%{node: node} = open, "lanes") do
    # one that is linked in two ways is shown once, with the first
    {lanes, _} =
      Enum.map_reduce(open.links, MapSet.new([node["id"]]), fn {relation, out?, near}, seen ->
        own = near |> Enum.reject(&(&1["id"] in seen)) |> Enum.take(@each)
        {{relation, out?, length(near), own}, MapSet.union(seen, MapSet.new(own, & &1["id"]))}
      end)

    lanes = for {_, _, _, [_ | _]} = lane <- lanes, do: lane
    {out, into} = Enum.split_with(lanes, &elem(&1, 1))
    this = %{id: "this", title: words(node["type"]), column: 1}

    %{
      layout: "lanes",
      groups: Enum.map(into, &group/1) ++ [this] ++ Enum.map(out, &group/1),
      parts: [part(node, "this") | for({_, _, _, near} = lane <- lanes, n <- near, do: part(n, group(lane).id))],
      links:
        for lane <- lanes do
          if elem(lane, 1),
            do: %{from: node["id"], to: group(lane).id},
            else: %{from: group(lane).id, to: node["id"]}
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
      links:
        for(
          %{"source" => a, "target" => b} <- open.edges,
          a != b and a in shown and b in shown,
          do: %{from: a, to: b}
        )
        |> Enum.uniq()
    }
  end

  defp group({relation, out?, count, near}) do
    more = if count > length(near), do: " (#{length(near)} of #{count})", else: ""

    if out?,
      do: %{id: "out:" <> relation, title: words(relation) <> more, column: 2},
      else: %{id: "in:" <> relation, title: words(relation) <> " this" <> more, column: 0}
  end

  defp part(n, group),
    do: %{id: n["id"], group: group, title: n["name"], about: words(n["type"]), loose: n["status"] == "provisional"}

  defp words(name),
    do: name |> String.replace("_", " ") |> String.replace(~r/(?<=[a-z])(?=[A-Z])/, " ") |> String.downcase()
end

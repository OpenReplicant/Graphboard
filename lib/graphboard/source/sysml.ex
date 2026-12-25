defmodule Graphboard.Source.SysML do
  @moduledoc """
  A model of a system in SysML v2, from the JSON that the standard's API gives (`"@type"`, `"@id"`). OpenSysML 0.14.1 makes it from the
  text notation, once it has found nothing wrong: `sysml -convert api-json model.sysml > model.json`.

  Taken are the kinds of the vocabulary `systems`: parts, ports, attributes, items, flows, choices with their options, requirements and what
  verifies them. A part that specializes another part is a configuration, and `chooses` the options that it gives the choices. A `dependency` is `depends_on`. What a
  part has from its definition is its own here. A thing's key is its qualified name; its name is as much of that as tells it apart.
  What else the model says (constraints, actions, states) is left out, and the load says how much of it there was.
  """
  @behaviour Graphboard.Source

  @kinds %{
    "PartUsage" => "Part",
    "PortUsage" => "Port",
    "AttributeUsage" => "Attribute",
    "ItemDefinition" => "Item",
    "FlowUsage" => "Flow",
    "RequirementUsage" => "Requirement",
    "VerificationCaseUsage" => "Verification"
  }
  @left_out ~w(ActionUsage StateUsage ConstraintUsage AssertConstraintUsage ConnectionUsage InterfaceUsage AllocationUsage UseCaseUsage CalculationUsage)

  @impl true
  def about, do: "A model of a system in SysML v2, as the JSON of the standard's API."

  @impl true
  def args, do: "model.json"

  @impl true
  def board, do: "systems"

  @impl true
  def read([file]), do: file |> File.read!() |> JSON.decode!() |> model()

  @doc "What `Graphboard.Graph.add/3` takes, from the model's elements."
  def model(elements) do
    all = Map.new(elements, &{&1["@id"], &1})
    variants = for %{"@type" => "VariantMembership"} = m <- elements, into: MapSet.new(), do: id(m["memberElement"])
    [root | _] = tops = for %{"@type" => "Package"} = p <- elements, top?(p, all), do: p
    m = %{all: all, variants: variants}
    things = Enum.reduce(tops, %{}, &walk(m, &1, [&1["declaredName"]], &2))
    keys = Map.new(things, fn {key, t} -> {key, [t.kind, key]} end)
    names = names(things)

    edges =
      Enum.flat_map(things, fn {key, t} -> own(m, keys, key, t) end) ++
        satisfied(m, keys, elements) ++ verified(m, keys, elements) ++ dependent(m, keys, elements)

    left = Enum.frequencies(for %{"@type" => t} <- elements, t in @left_out, do: t)

    %{
      "origin" => "sysml",
      "under" => root["declaredName"] <> "::",
      "nodes" =>
        for({key, t} <- things, do: %{"type" => t.kind, "key" => key, "name" => names[key], "props" => t.props}),
      "edges" => edges |> Enum.reject(&(nil in Map.values(&1))) |> Enum.uniq(),
      "documents" =>
        for(
          {key, %{props: %{"title" => text}} = t} <- things,
          do: %{"uri" => key, "title" => names[key], "text" => text, "about" => [t.kind, key]}
        ),
      "say" => if(left == %{}, do: [], else: ["left out: " <> Enum.map_join(left, ", ", fn {t, n} -> "#{n} #{t}" end)])
    }
  end

  defp top?(p, all), do: match?(%{"@type" => "Namespace"}, all[id(p["owner"])] || %{"@type" => "Namespace"})

  ## The things

  defp walk(m, e, path, things) do
    for kid <- kids(m, e), kind = kind(m, kid), name = kid["declaredName"] || kid["name"], reduce: things do
      things ->
        path = path ++ [name]
        new = %{kind: kind, props: props(m, kid), element: kid, parent: path |> Enum.drop(-1) |> key()}
        # what a part says itself goes before what its definition says
        things = Map.update(things, key(path), new, &%{&1 | props: Map.merge(&1.props, new.props)})

        if kind in ["Configuration", "Flow", "Verification"],
          do: things,
          else: Enum.reduce(definitions(m, kid) ++ [kid], things, &walk(m, &1, path, &2))
    end
  end

  defp kind(m, %{"@type" => type} = e) do
    cond do
      e["@id"] in m.variants ->
        "Variant"

      e["isVariation"] ->
        "Variation"

      type == "PartUsage" and Enum.any?(refs(e["subsets"]), &match?(%{"@type" => "PartUsage"}, m.all[&1])) ->
        "Configuration"

      true ->
        @kinds[type]
    end
  end

  defp definitions(m, e), do: for(i <- refs(e["type"]), %{"@type" => "PartDefinition"} = d <- [m.all[i]], do: d)

  defp props(m, e) do
    notes =
      for %{"@type" => "MetadataUsage"} = note <- kids(m, e),
          of = m.all[note["type"] |> refs() |> List.first()],
          part <- kids(m, note),
          value = literal(m, part),
          value != nil,
          do: {"#{of["declaredName"]}.#{part["name"]}", value}

    doc = Enum.find_value(kids(m, e), &(&1["@type"] == "Documentation" && String.trim(&1["body"] || "")))

    [{"title", doc}, {"value", literal(m, e)}, {"labels", e["declaredShortName"] && [e["declaredShortName"]]} | notes]
    |> Enum.reject(fn {_, v} -> v in [nil, ""] end)
    |> Map.new()
  end

  # its own name if nothing else has it, or as much of the way to it as nothing else has. Options, ports and numbers have what they are
  # of before it in any case: `long` and `off` are words that anybody may use
  defp names(things) do
    ways =
      for {key, t} <- things,
          parts = String.split(key, "::"),
          least = if(t.kind in ["Variant", "Port", "Attribute"], do: min(2, length(parts)), else: 1),
          n <- length(parts)..least//-1,
          do: {key, parts |> Enum.take(-n) |> Enum.join(".")}

    many = ways |> Enum.uniq() |> Enum.frequencies_by(&elem(&1, 1))
    # the shortest comes last
    for {key, way} <- ways, many[way] == 1, into: %{}, do: {key, way}
  end

  ## The links

  defp own(m, keys, key, t) do
    me = keys[key]

    up =
      case {t.kind, keys[t.parent]} do
        {_, nil} -> []
        {"Variant", up} -> [link(me, "variant_of", up)]
        {_, up} -> [link(me, "part_of", up)]
      end

    up ++
      case t.kind do
        "Configuration" -> for {_, option} <- choices(m, t.element), do: link(me, "chooses", keys[option])
        "Flow" -> flow(m, keys, me, t.element)
        _ -> []
      end
  end

  defp flow(m, keys, me, e) do
    [from, to] =
      for %{"@type" => "FlowEnd"} = end_ <- kids(m, e) do
        part = place(m, m.all[id(end_["ownedReferenceSubsetting"])]["referencedFeature"])
        port = Enum.find_value(kids(m, end_), & &1["name"])
        (port && keys["#{part}::#{port}"]) || keys[part]
      end

    items = for %{"@type" => "PayloadFeature"} = p <- kids(m, e), i <- refs(p["type"]), do: place(m, i)
    [link(me, "flows_from", from), link(me, "flows_to", to) | for(i <- items, do: link(me, "carries", keys[i]))]
  end

  # which option each choice has, those of what it specializes first
  defp choices(m, e) do
    before =
      for i <- refs(e["subsets"]),
          %{"@type" => "PartUsage"} = from <- [m.all[i]],
          reduce: %{},
          do: (acc -> Map.merge(acc, choices(m, from)))

    e |> chosen(m) |> Enum.into(before)
  end

  defp chosen(e, m) do
    for kid <- kids(m, e), kid["redefines"] != nil, choice <- choice(m, kid) ++ chosen(kid, m), do: choice
  end

  defp choice(m, e) do
    with %{"@type" => "FeatureReferenceExpression"} = value <- m.all[id(e["value"])],
         do: [{first(m, e), place(m, value["referent"])}],
         else: (_ -> [])
  end

  # what a redefinition of a redefinition is of
  defp first(m, e), do: if(from = m.all[e["redefines"] |> refs() |> List.first()], do: first(m, from), else: e["@id"])

  defp satisfied(m, keys, elements) do
    for %{"@type" => "SatisfyRequirementUsage"} = s <- elements,
        subject <- kids(m, s),
        value = m.all[id(subject["value"])],
        do: link(keys[place(m, value["referent"])], "satisfies", keys[place(m, s["references"])])
  end

  defp verified(m, keys, elements) do
    for %{"@type" => "RequirementVerificationMembership"} = v <- elements,
        do:
          link(
            keys[verification(m, id(v["owningRelatedElement"]))],
            "verifies",
            keys[place(m, v["referencedConstraint"])]
          )
  end

  defp dependent(m, keys, elements) do
    for %{"@type" => "Dependency"} = d <- elements,
        client <- refs(d["client"]),
        supplier <- refs(d["supplier"]),
        do: link(keys[place(m, client)], "depends_on", keys[place(m, supplier)])
  end

  defp verification(m, i) do
    case m.all[i] do
      %{"@type" => "VerificationCaseUsage"} -> place(m, i)
      %{"owner" => owner} -> verification(m, id(owner))
      _ -> nil
    end
  end

  # the key of what is pointed at: by name, or by a way through several (`system.chatModel.ask`)
  defp place(m, ref) do
    case m.all[id(ref)] do
      %{"chainingFeature" => [first | rest]} -> Enum.reduce(rest, place(m, first), &"#{&2}::#{called(m.all[id(&1)])}")
      %{"qualifiedName" => name} -> String.replace(name, "'", "")
      _ -> nil
    end
  end

  defp link(a, relation, b), do: %{"source" => a, "relation" => relation, "target" => b}
  defp called(e), do: e["declaredName"] || e["name"]
  defp key(path), do: Enum.join(path, "::")
  defp kids(m, e), do: for(i <- refs(e["ownedMember"]), kid = m.all[i], do: kid)
  defp refs(what), do: what |> List.wrap() |> Enum.map(&id/1)
  defp id(%{"@id" => id}), do: id
  defp id(id), do: id

  defp literal(m, e) do
    case m.all[id(e["value"])] do
      %{"@type" => "Literal" <> _, "value" => value} -> value
      _ -> nil
    end
  end
end

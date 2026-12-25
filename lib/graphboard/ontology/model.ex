defmodule Graphboard.Ontology.Model do
  @moduledoc """
  What of an ontology's triples can be kinds here: its classes as kinds of things, its object properties as kinds of links, with the
  pairs of `rdfs:domain` and `rdfs:range` (or schema.org's `domainIncludes`, `rangeIncludes`), `rdfs:subClassOf`, labels and comments.
  Properties whose values are texts, numbers or days are only counted: here those are properties of a thing, which need no kind.
  """

  @rdf "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  @rdfs "http://www.w3.org/2000/01/rdf-schema#"
  @owl "http://www.w3.org/2002/07/owl#"
  @xsd "http://www.w3.org/2001/XMLSchema#"
  @skos "http://www.w3.org/2004/02/skos/core#"
  @dc "http://purl.org/dc/terms/"
  @dc11 "http://purl.org/dc/elements/1.1/"
  @schemas ["https://schema.org/", "http://schema.org/"]
  # what may be anything
  @anything [@owl <> "Thing", @rdfs <> "Resource", "https://schema.org/Thing", "http://schema.org/Thing"]

  @classes [@owl <> "Class", @rdfs <> "Class"]
  @links for t <- ~w(ObjectProperty TransitiveProperty SymmetricProperty InverseFunctionalProperty), do: @owl <> t
  @values [@owl <> "DatatypeProperty", @owl <> "AnnotationProperty", @owl <> "OntologyProperty"]

  @doc """
  `%{"iri", "title", "version", "licence", "prefix", "terms", "left_out"}` of triples. A term is `%{"iri", "kind", "local", "label",
  "about", "parents"}`, a link also `"sources"`, `"targets"` (IRIs; empty is anything) and `"transitive"`.
  """
  def of(triples) do
    by = Enum.group_by(triples, &elem(&1, 0), fn {_, p, o} -> {p, o} end)
    subjects = for {s, about} <- by, is_binary(s), into: %{}, do: {s, group(about)}
    types = fn iri -> subjects[iri][@rdf <> "type"] || [] end
    datatypes = datatypes(subjects)
    value? = &(MapSet.member?(datatypes, &1) or String.starts_with?(&1, @xsd))

    classes =
      for {iri, _} <- subjects, Enum.any?(types.(iri), &(&1 in @classes)), not builtin?(iri), not value?.(iri), do: iri

    properties =
      for {iri, _} <- subjects,
          t = types.(iri),
          (@rdf <> "Property") in t or Enum.any?(t, &(&1 in @links or &1 in @values)),
          iri not in classes,
          not builtin?(iri),
          do: iri

    {links, values} =
      properties
      |> Enum.map(fn iri ->
        about = subjects[iri]
        ranges = members(about, by, [@rdfs <> "range" | for(s <- @schemas, do: s <> "rangeIncludes")])
        link_range = Enum.reject(ranges, value?)

        cond do
          Enum.any?(types.(iri), &(&1 in @values)) and not Enum.any?(types.(iri), &(&1 in @links)) -> nil
          ranges != [] and link_range == [] -> nil
          true -> {iri, about, link_range}
        end
      end)
      |> Enum.split_with(& &1)

    class_terms =
      for iri <- classes, do: term(iri, "thing", subjects[iri], %{"parents" => parents(subjects[iri], value?)})

    link_terms =
      for {iri, about, range} <- links do
        term(iri, "link", about, %{
          "parents" => [],
          "sources" => ends(members(about, by, [@rdfs <> "domain" | for(s <- @schemas, do: s <> "domainIncludes")])),
          "targets" => ends(range),
          "transitive" => (@owl <> "TransitiveProperty") in types.(iri)
        })
      end

    onto =
      Enum.find(Map.keys(subjects), &((@owl <> "Ontology") in types.(&1))) ||
        Enum.find(Map.keys(subjects), &((@skos <> "ConceptScheme") in types.(&1)))

    head = subjects[onto] || %{}

    %{
      "iri" => onto,
      "title" => text(head, [@dc <> "title", @dc11 <> "title", @rdfs <> "label"]),
      "version" => text(head, [@owl <> "versionInfo", @owl <> "versionIRI"]),
      "licence" => text(head, [@dc <> "license", "http://creativecommons.org/ns#license", @dc <> "rights"]),
      "prefix" => text(head, ["http://purl.org/vocab/vann/preferredNamespacePrefix"]),
      "terms" => Enum.sort_by(class_terms ++ link_terms, &{&1["kind"] == "link", &1["iri"]}),
      "left_out" => %{
        "value properties" => length(values),
        "other things declared" => map_size(subjects) - length(classes) - length(properties) - if(onto, do: 1, else: 0)
      }
    }
  end

  defp group(about), do: Enum.group_by(about, &elem(&1, 0), &elem(&1, 1))

  defp builtin?(iri), do: String.starts_with?(iri, [@rdf, @rdfs, @owl, @xsd])

  # texts, numbers, days and the like, also those that an ontology declares itself, as schema.org does
  defp datatypes(subjects) do
    named =
      for {iri, about} <- subjects,
          Enum.any?(
            about[@rdf <> "type"] || [],
            &(&1 == @rdfs <> "Datatype" or &1 in Enum.map(@schemas, fn s -> s <> "DataType" end))
          ),
          into: MapSet.new(),
          do: iri

    named =
      MapSet.union(
        named,
        MapSet.new([
          @rdfs <> "Literal",
          @rdf <> "langString",
          @rdf <> "PlainLiteral",
          @rdf <> "XMLLiteral",
          @rdf <> "HTML",
          @owl <> "real",
          @owl <> "rational"
        ])
      )

    narrower(subjects, named)
  end

  defp narrower(subjects, found) do
    more =
      for {iri, about} <- subjects,
          not MapSet.member?(found, iri),
          Enum.any?(about[@rdfs <> "subClassOf"] || [], &MapSet.member?(found, &1)),
          into: MapSet.new(),
          do: iri

    if MapSet.size(more) == 0, do: found, else: narrower(subjects, MapSet.union(found, more))
  end

  # what the predicates name; of an `owl:unionOf`, each of them. Other blank nodes, such as restrictions, say nothing here
  defp members(about, by, predicates) do
    predicates
    |> Enum.flat_map(&(about[&1] || []))
    |> Enum.flat_map(fn
      iri when is_binary(iri) -> [iri]
      {:blank, _} = b -> union(group(by[b] || []), by)
      _ -> []
    end)
    |> Enum.uniq()
  end

  defp union(about, by) do
    case about[@owl <> "unionOf"] do
      [head | _] -> items(head, by, 0)
      _ -> []
    end
  end

  defp items({:blank, _} = cell, by, n) when n < 1_000 do
    about = group(by[cell] || [])
    first = for iri <- about[@rdf <> "first"] || [], is_binary(iri), do: iri

    first ++ Enum.flat_map(Enum.take(about[@rdf <> "rest"] || [], 1), &items(&1, by, n + 1))
  end

  defp items(_, _, _), do: []

  defp parents(about, value?) do
    for iri <- about[@rdfs <> "subClassOf"] || [],
        is_binary(iri),
        iri not in @anything,
        not value?.(iri),
        uniq: true,
        do: iri
  end

  defp ends(iris), do: if(Enum.any?(iris, &(&1 in @anything)), do: [], else: iris)

  defp term(iri, kind, about, more) do
    deprecated? =
      Enum.any?(about[@owl <> "deprecated"] || [], &match?({:literal, "true", _, _}, &1)) or
        Enum.any?(@schemas, &about[&1 <> "supersededBy"])

    comment = text(about, [@rdfs <> "comment", @skos <> "definition", @dc <> "description"]) || ""

    Map.merge(more, %{
      "iri" => iri,
      "kind" => kind,
      "local" => iri |> String.split(["#", "/", ":"], trim: true) |> List.last() || "",
      "label" => text(about, [@rdfs <> "label", @skos <> "prefLabel"]),
      "about" => String.slice(if(deprecated?, do: "(deprecated) " <> comment, else: comment), 0, 2_000)
    })
  end

  # of the first predicate that says something: in English, else without a language, else any
  defp text(about, predicates) do
    Enum.find_value(predicates, fn p ->
      case about[p] do
        nil ->
          nil

        all ->
          best =
            Enum.min_by(all, fn
              {:literal, _, "en" <> _, _} -> 0
              {:literal, _, nil, _} -> 1
              iri when is_binary(iri) -> 2
              _ -> 3
            end)

          case best do
            {:literal, t, _, _} -> t |> String.trim() |> String.slice(0, 4_000)
            iri when is_binary(iri) -> iri
            _ -> nil
          end
      end
    end)
  end
end

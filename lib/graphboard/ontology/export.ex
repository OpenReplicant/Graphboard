defmodule Graphboard.Ontology.Export do
  @moduledoc """
  A vocabulary or a board as Turtle, of what the caller may read.

  A kind taken from an ontology, or added by an admin, is written with its `iri`. One that came with Graphboard is
  `urn:graphboard:term:NAME`, with `skos:closeMatch` to the published term that its `iri` means, since it is not quite that term. A
  thing is `urn:uuid:ID`, with its key, so that the file can be read back (`Graphboard.Source.RDF`). A link's pairs become one `rdfs:domain` and one `rdfs:range`, each a union, so which goes with which is lost.
  """
  alias Graphboard.DB
  alias Graphboard.RDF

  @rdf "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  @rdfs "http://www.w3.org/2000/01/rdf-schema#"
  @owl "http://www.w3.org/2002/07/owl#"
  @skos "http://www.w3.org/2004/02/skos/core#"
  @dc "http://purl.org/dc/terms/"

  @things 50_000
  @links 200_000

  @doc "`{:ok, turtle}` of a vocabulary (a name), for whoever is signed in."
  def vocabulary(by, name) do
    DB.as(by, fn ->
      case DB.one("select * from graphboard.vocabulary where name = $1", [name]) do
        nil ->
          {:error, :not_found}

        v ->
          terms = terms()
          own = terms |> Map.values() |> Enum.filter(&(&1["vocabulary"] == name)) |> Enum.sort_by(& &1["name"])
          head = if(!v["builtin"] && v["iri"], do: v["iri"], else: "urn:graphboard:vocabulary:#{name}")

          head_triples =
            [{head, @rdf <> "type", @owl <> "Ontology"}, {head, @rdfs <> "label", text(name)}] ++
              for {p, value} <- [
                    {@rdfs <> "comment", v["about"]},
                    {@owl <> "versionInfo", v["version"]},
                    {@dc <> "license", v["licence"]},
                    {@dc <> "source", v["source"]}
                  ],
                  value not in [nil, ""],
                  do: {head, p, text(value)}

          {:ok, RDF.write(head_triples ++ lists(Enum.flat_map(own, &term(&1, terms))))}
      end
    end)
    |> unwrap()
  end

  @doc """
  `{:ok, turtle}` of a board (a name) that the caller may read: its things, and the confirmed links of the board between things
  that the caller may read, with the kinds they are of. Not its documents, what is retired, or links that are provisional.
  """
  def board(by, name) do
    DB.as(by, fn ->
      case DB.one("select id from graphboard.board where name = $1", [name]) do
        nil -> {:error, :not_found}
        %{"id" => id} -> board_triples(id)
      end
    end)
    |> unwrap()
  end

  defp board_triples(id) do
    things =
      DB.all(
        "select id, type, key, name, props, status from graphboard.node where board = $1::text::uuid and status <> 'retired' order by created_at, id limit $2",
        [id, @things + 1]
      )

    links =
      DB.all(
        """
        select e.source, e.relation, e.target from graphboard.edge e
          join graphboard.node a on a.id = e.source join graphboard.node b on b.id = e.target
         where e.board = $1::text::uuid and e.status = 'confirmed' and a.status <> 'retired' and b.status <> 'retired'
         order by e.created_at, e.id limit $2
        """,
        [id, @links + 1]
      )

    if length(things) > @things or length(links) > @links do
      {:error, "the board is too large to be written at once: more than #{@things} things or #{@links} links"}
    else
      terms = terms()
      thing = fn id -> "urn:uuid:#{id}" end

      about =
        Enum.flat_map(things, fn t ->
          s = thing.(t["id"])
          props = t["props"] || %{}
          labels = if is_list(props["labels"]), do: props["labels"], else: []

          [{s, @rdf <> "type", iri(terms[t["type"]])}, {s, @rdfs <> "label", text(t["name"])}] ++
            [{s, "urn:graphboard:key", text(t["key"])}] ++
            for(l <- labels, is_binary(l), do: {s, @skos <> "altLabel", text(l)}) ++
            for(
              {k, v} <- props,
              k != "labels",
              is_binary(v) or is_number(v) or is_boolean(v),
              do: {s, "urn:graphboard:property:" <> URI.encode(k, &URI.char_unreserved?/1), value(v)}
            ) ++
            if(t["status"] == "provisional", do: [{s, "urn:graphboard:status", text("provisional")}], else: [])
        end)

      linked = for l <- links, do: {thing.(l["source"]), iri(terms[l["relation"]]), thing.(l["target"])}
      {:ok, RDF.write(about ++ linked)}
    end
  end

  defp unwrap({:ok, {:ok, text}}), do: {:ok, text}
  defp unwrap(other), do: other

  defp text(t), do: {:literal, to_string(t), nil, nil}
  defp value(v) when is_binary(v), do: text(v)
  defp value(v) when is_boolean(v), do: {:literal, to_string(v), nil, "http://www.w3.org/2001/XMLSchema#boolean"}
  defp value(v) when is_integer(v), do: {:literal, to_string(v), nil, "http://www.w3.org/2001/XMLSchema#integer"}
  defp value(v), do: {:literal, to_string(v), nil, "http://www.w3.org/2001/XMLSchema#double"}

  defp terms do
    for t <-
          DB.all("""
          select t.name, t.kind, t.parent, t.iri, t.about, t.transitive, t.vocabulary, v.builtin,
                 (select coalesce(jsonb_agg(jsonb_build_array(e.source, e.target) order by e.source, e.target), '[]') from graphboard.term_ends e where e.relation = t.name) as ends
            from graphboard.term t join graphboard.vocabulary v on v.name = t.vocabulary
          """),
        into: %{},
        do: {t["name"], t}
  end

  defp iri(%{"builtin" => false, "iri" => iri}) when is_binary(iri), do: iri
  defp iri(%{"name" => name}), do: "urn:graphboard:term:" <> URI.encode(name, &URI.char_unreserved?/1)

  defp term(t, terms) do
    s = iri(t)
    class = if t["kind"] == "thing", do: @owl <> "Class", else: @owl <> "ObjectProperty"

    [{s, @rdf <> "type", class}, {s, @rdfs <> "label", text(t["name"])}] ++
      if(t["about"] != "", do: [{s, @rdfs <> "comment", text(t["about"])}], else: []) ++
      if(t["builtin"] && t["iri"], do: [{s, @skos <> "closeMatch", t["iri"]}], else: []) ++
      if(t["parent"], do: [{s, @rdfs <> "subClassOf", iri(terms[t["parent"]])}], else: []) ++
      if(t["transitive"], do: [{s, @rdf <> "type", @owl <> "TransitiveProperty"}], else: []) ++
      for {predicate, side} <- [{@rdfs <> "domain", 0}, {@rdfs <> "range", 1}],
          names = Enum.map(t["ends"], &Enum.at(&1, side)),
          names != [] and nil not in names do
        case names |> Enum.uniq() |> Enum.map(&iri(terms[&1])) do
          [one] -> {s, predicate, one}
          many -> {s, predicate, {:union, many}}
        end
      end
  end

  # each `{:union, iris}` as a class of its own, `owl:unionOf` a list
  defp lists(triples) do
    triples
    |> Enum.flat_map_reduce(0, fn
      {s, p, {:union, iris}}, n ->
        class = {:blank, n + 1}
        cells = for i <- 1..length(iris), do: {:blank, n + 1 + i}
        rest = tl(cells) ++ [@rdf <> "nil"]

        written =
          for {cell, iri, next} <- Enum.zip([cells, iris, rest]),
              triple <- [{cell, @rdf <> "first", iri}, {cell, @rdf <> "rest", next}],
              do: triple

        head = [{s, p, class}, {class, @rdf <> "type", @owl <> "Class"}, {class, @owl <> "unionOf", hd(cells)}]
        {head ++ written, n + 1 + length(iris)}

      triple, n ->
        {[triple], n}
    end)
    |> elem(0)
  end
end

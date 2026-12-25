defmodule Graphboard.Ontology.Export do
  @moduledoc """
  A vocabulary or a board as Turtle, of what the caller may read.

  A kind that is the published term of its `iri` is written as that: one taken from an ontology, added by an admin, or of those
  that came with Graphboard the ones that mean the same. One that is only near its term (`match`) is `urn:graphboard:term:NAME`, with
  `skos:broadMatch` or `skos:closeMatch` to it; so is one with no `iri`. Of a kind that came with Graphboard and is a term, nothing is
  said of what it joins or how it is followed: that is the publisher's to say.

  Where a vocabulary's descriptions are under a share-alike licence, the file says so, at its top and as `dcterms:rights`.

  A thing is `urn:uuid:ID`, with its key, so that the file can be read back (`Graphboard.Source.RDF`). A link's pairs become one `rdfs:domain` and one `rdfs:range`, each a union, so which goes with which is lost.
  """
  alias Graphboard.{DB, Ontology}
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

          licence = own != [] && share_alike(v)
          {comment, rights} = if licence, do: notice(v, head, licence), else: {"", []}
          {:ok, comment <> RDF.write(head_triples ++ rights ++ lists(Enum.flat_map(own, &term(&1, terms))))}
      end
    end)
    |> unwrap()
  end

  @doc """
  The share-alike licence that the descriptions of a vocabulary (as `Graphboard.Vocabulary.list/1` gives it) are under, or `nil`: what
  was kept of it says so, or the catalog does for an ontology of its IRI, since a file need not say.
  """
  def share_alike(%{"taken_at" => nil}), do: nil

  def share_alike(v) do
    listed = Enum.find(Ontology.catalog()["ontologies"], &(&1["namespace"] == v["iri"]))

    Enum.find([v["licence"], listed && listed["licence"]], fn licence ->
      is_binary(licence) and licence =~ ~r/by[- ]sa\b|share[- ]?alike|\bODbL\b|\bGFDL\b/i
    end)
  end

  # for whoever reads the file, and for programs that keep only what is stated
  defp notice(v, head, licence) do
    # a licence that a file states may be long, or of several lines
    licence = licence |> String.replace(~r/\s+/, " ") |> String.slice(0, 200)

    said =
      "The descriptions (rdfs:comment) of the terms here are from #{v["iri"]}, under #{licence}, a share-alike licence: " <>
        "who passes them on, changed or not, does so under the same licence and names where they are from."

    link =
      case Regex.run(~r/\ACC BY-SA (\d\.\d)/i, licence) do
        [_, n] -> [{head, @dc <> "license", "https://creativecommons.org/licenses/by-sa/#{n}/"}]
        nil -> []
      end

    {"# " <> said <> "\n\n", [{head, @dc <> "rights", text(said)} | link]}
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
          select t.name, t.kind, t.parent, t.iri, t.match, t.about, t.transitive, t.vocabulary, v.builtin,
                 (select coalesce(jsonb_agg(jsonb_build_array(e.source, e.target) order by e.source, e.target), '[]') from graphboard.term_ends e where e.relation = t.name) as ends
            from graphboard.term t join graphboard.vocabulary v on v.name = t.vocabulary
          """),
        into: %{},
        do: {t["name"], t}
  end

  defp iri(%{"match" => nil, "iri" => iri}) when is_binary(iri), do: iri
  defp iri(%{"name" => name}), do: "urn:graphboard:term:" <> URI.encode(name, &URI.char_unreserved?/1)

  defp term(t, terms) do
    s = iri(t)
    class = if t["kind"] == "thing", do: @owl <> "Class", else: @owl <> "ObjectProperty"

    [{s, @rdf <> "type", class}, {s, @rdfs <> "label", text(t["name"])}] ++
      if(t["about"] != "", do: [{s, @rdfs <> "comment", text(t["about"])}], else: []) ++
      if(t["match"] && t["iri"], do: [{s, @skos <> t["match"], t["iri"]}], else: []) ++
      if(t["builtin"] && s == t["iri"], do: [], else: axioms(s, t, terms))
  end

  # what holds of a kind: its wider kind, whether it is followed all the way, and what it joins
  defp axioms(s, t, terms) do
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

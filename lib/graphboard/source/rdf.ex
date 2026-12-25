defmodule Graphboard.Source.RDF do
  @moduledoc """
  Data in RDF, not a vocabulary: a Turtle, RDF/XML or JSON-LD file (`Graphboard.Source.JSONLD`) read into a board.

  A subject becomes a thing when its `rdf:type` is the IRI of a kind that the board's vocabularies have; a statement between two such
  things becomes a link when its predicate is the IRI of a kind of link that may join them; what else is said of a thing with texts,
  numbers or truth values becomes its properties. Nothing is guessed: what no kind fits is left out, and the load says how much.

  A kind that came with Graphboard has an IRI that may be wider than the kind (`Decision` has that of `prov:Entity`), so it is a
  thing's kind only when the names agree too. A thing's key is its IRI. What a board gave as Turtle
  (`Graphboard.Ontology.Export`) comes back with its kinds, keys, names, labels, properties, status and links.
  """
  @behaviour Graphboard.Source
  alias Graphboard.RDF
  alias Graphboard.Source.{Input, JSONLD}

  @rdf "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  @owl "http://www.w3.org/2002/07/owl#"
  @rdfs "http://www.w3.org/2000/01/rdf-schema#"
  @xsd "http://www.w3.org/2001/XMLSchema#"
  @skos "http://www.w3.org/2004/02/skos/core#"
  @here "urn:graphboard:"
  # by preference
  @names [
    @rdfs <> "label",
    @skos <> "prefLabel",
    "http://purl.org/dc/terms/title",
    "http://xmlns.com/foaf/0.1/name",
    "https://schema.org/name",
    "http://schema.org/name"
  ]
  # a narrower property than a link's IRI says the link too
  @aliases %{(@skos <> "broader") => @skos <> "broaderTransitive"}
  @most_things 100_000
  @most_props 200
  @most_key 2_000

  @impl true
  def board, do: "data"

  @impl true
  def about, do: "Data in RDF (Turtle, RDF/XML, JSON-LD), by the terms that the board's vocabularies have."

  @impl true
  def args, do: "data.ttl"

  @impl true
  def read(_), do: raise("rdf needs the kinds of the graph: read it with bin/graphboard-load")

  @impl true
  def read_with([file | name], ask) do
    board = System.get_env("GRAPHBOARD_BOARD", board())
    kept = for v <- ask.("/api/vocabularies"), board in v["boards"], do: v["name"]

    terms =
      Enum.filter(ask.("/api/terms"), &(kept == [] or &1["vocabulary"] in ["common", "concepts" | kept]))

    builtin = for v <- ask.("/api/vocabularies"), v["builtin"], into: MapSet.new(), do: v["name"]
    name = Input.name(file, List.first(name))
    # one that was taken from a standard has its exact IRI, also when it came with Graphboard
    terms = Enum.map(terms, &Map.put(&1, "builtin", &1["vocabulary"] in builtin and !&1["taken"]))
    data(Input.file!(file), name, terms)
  end

  @doc """
  What `Graphboard.Graph.add/3` takes, from the text of a file called `name`; `terms` are those of `Graphboard.Graph.terms/1` that the
  board may use, each with `"builtin"`.
  """
  def data(text, name, terms) do
    triples = triples(text, name)

    said =
      triples
      |> Enum.reduce(%{}, fn {s, p, o}, acc -> Map.update(acc, s, [{p, o}], &[{p, o} | &1]) end)
      |> Map.new(fn {s, po} -> {s, po |> Enum.reverse() |> Enum.uniq()} end)

    kinds = kinds(terms)
    # as they stand in the file, so that the same file is read the same way again
    subjects = triples |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    {things, left} =
      Enum.reduce(subjects, {%{}, %{untyped: [], unknown: [], several: [], schema: [], bare: []}}, fn s,
                                                                                                      {things, left} ->
        po = said[s]
        types = for {p, o} <- po, p == @rdf <> "type", is_binary(o), do: o
        found = types |> Enum.map(&kind(kinds, &1)) |> Enum.reject(&is_nil/1) |> Enum.uniq()

        cond do
          # a cell of a list
          Enum.any?(po, &(elem(&1, 0) == @rdf <> "first")) ->
            {things, left}

          Enum.any?(types, &declaration?/1) ->
            {things, Map.update!(left, :schema, &[short(List.first(types)) | &1])}

          found == [] ->
            # what only types something else, such as the IRI of a class, is not a thing left out
            if types == [],
              do: {things, Map.update!(left, :untyped, &[short(s) | &1])},
              else: {things, Map.update!(left, :unknown, &(Enum.map(types, fn t -> short(t) end) ++ &1))}

          true ->
            [type | more] = narrowest(found, kinds.parents)
            left = if more == [], do: left, else: Map.update!(left, :several, &[short(s) | &1])

            case thing(s, type, po) do
              nil -> {things, Map.update!(left, :bare, &[type | &1])}
              thing -> {Map.put(things, s, thing), left}
            end
        end
      end)

    if map_size(things) > @most_things, do: raise("there are more than #{@most_things} things in it")

    {links, unlinked} =
      Enum.reduce(subjects, {[], %{predicate: [], ends: [], outside: []}}, fn s, acc ->
        if from = things[s],
          do: Enum.reduce(said[s], acc, &link(&1, from, things, kinds, &2)),
          else: acc
      end)

    nodes =
      things
      |> Map.values()
      |> Enum.group_by(&[&1["type"], &1["key"]])
      |> Enum.map(fn {_, same} ->
        Enum.reduce(
          same,
          &Map.merge(&2, &1, fn
            "props", a, b -> Map.merge(a, b)
            _, a, _ -> a
          end)
        )
      end)

    %{
      "origin" => "rdf " <> name,
      # what has gone is what this file gave before and no longer does
      "under" => "",
      "own" => true,
      "nodes" => Enum.sort_by(nodes, &[&1["type"], &1["key"]]),
      "edges" => links |> Enum.reverse() |> Enum.uniq(),
      "documents" => [],
      "say" =>
        if(triples == [], do: ["there is no statement in it"], else: []) ++
          Input.say([
            {"left out, of no kind that the board has", left.unknown},
            {"left out, of no kind at all", left.untyped},
            {"left out, part of a vocabulary and not data (that is for /ontologies)", left.schema},
            {"left out, blank with nothing to know it by", left.bare},
            {"of several kinds, and taken as one", left.several},
            {"statements left out, no kind of link has the predicate", unlinked.predicate},
            {"statements left out, the link does not join these kinds", unlinked.ends},
            {"statements left out, what they point to is not a thing here", unlinked.outside}
          ])
    }
  end

  defp triples(text, name) do
    base = "file:///" <> URI.encode(name, &URI.char_unreserved?/1)

    read =
      if String.starts_with?(String.trim_leading(text), ["{", "[{", "[\n"]) or String.ends_with?(name, ".jsonld"),
        do: JSONLD.read(text, base),
        else: RDF.read(text, base: base)

    case read do
      {:ok, triples} -> triples
      {:error, why} -> raise why
    end
  end

  ## The kinds

  defp kinds(terms) do
    links = Enum.filter(terms, &(&1["kind"] == "link"))

    %{
      things: Enum.filter(terms, &(&1["kind"] == "thing" and &1["iri"] != nil)) |> Enum.group_by(& &1["iri"]),
      links: Enum.filter(links, & &1["iri"]) |> Enum.group_by(& &1["iri"]),
      named: Map.new(terms, &{{&1["kind"], &1["name"]}, &1}),
      parents: Map.new(terms, &{&1["name"], &1["parent"]})
    }
  end

  # the kind of thing that an IRI is, or nil when none or more than one fits
  defp kind(kinds, @here <> "term:" <> name),
    do: get_in(kinds.named, [{"thing", URI.decode(name)}, "name"])

  defp kind(kinds, iri) do
    fit = Enum.filter(kinds.things[iri] || [], &(not &1["builtin"] or agrees?(&1, iri)))

    case Enum.filter(fit, &agrees?(&1, iri)) do
      [one] -> one["name"]
      _ -> if match?([_], fit), do: hd(fit)["name"]
    end
  end

  defp agrees?(term, iri) do
    bare = &(&1 |> String.downcase() |> String.replace("_", ""))
    bare.(term["name"]) == bare.(short_name(iri))
  end

  # `name` and the wider kinds of it
  defp up(name, parents, n \\ 0) do
    case parents[name] do
      nil -> [name]
      parent when n < 100 -> [name | up(parent, parents, n + 1)]
      _ -> [name]
    end
  end

  # one that is wider than another says less; `Thing` says least
  defp narrowest(found, parents) do
    wider = Enum.flat_map(found, &tl(up(&1, parents)))

    case Enum.reject(found, &(&1 in wider or (&1 == "Thing" and length(found) > 1))) do
      [] -> found
      narrow -> narrow
    end
  end

  defp declaration?(type) do
    (String.starts_with?(type, [@owl, @rdfs]) and type != @owl <> "NamedIndividual" and type != @owl <> "Thing") or
      type == @rdf <> "Property"
  end

  ## The things

  defp thing(subject, type, po) do
    literals = for {p, {:literal, _, _, _} = o} <- po, do: {p, o}
    of = fn p -> for {^p, {:literal, v, _, _}} <- literals, do: Input.text(v) end
    {naming, name} = name(literals)
    status = if "provisional" in of.(@here <> "status"), do: "provisional", else: "confirmed"
    key = List.first(of.(@here <> "key")) || key(subject, type, po)

    if key not in [nil, ""] and byte_size(key) <= @most_key do
      labels = of.(@skos <> "altLabel")
      own = [@here <> "key", @here <> "status", @skos <> "altLabel"]

      values =
        literals
        |> Enum.reject(fn {p, o} -> p in own or (p == naming and elem(o, 1) == name) end)
        |> Enum.group_by(&elem(&1, 0), fn {_, o} -> value(o) end)
        |> Enum.take(@most_props)

      # two predicates whose names end alike are told apart by their IRIs
      short = Enum.frequencies_by(values, fn {p, _} -> short_name(p) end)

      props =
        for {p, vs} <- values, into: %{} do
          named =
            case p do
              @here <> "property:" <> name -> URI.decode(name)
              _ -> if short[short_name(p)] == 1 and short_name(p) != "labels", do: short_name(p), else: p
            end

          {named, if(match?([_], vs), do: hd(vs), else: Enum.sort(Enum.uniq(vs)))}
        end

      %{
        "type" => type,
        "key" => key,
        "name" => if(name in [nil, ""], do: short_name(key), else: name),
        "status" => status,
        "props" => if(labels == [], do: props, else: Map.put(props, "labels", labels))
      }
    end
  end

  defp name(literals) do
    Enum.find_value(@names, {nil, nil}, fn p ->
      case for {^p, {:literal, v, lang, _}} <- literals, v != "", do: {lang, v} do
        [] ->
          nil

        all ->
          {_, v} =
            Enum.min_by(all, fn
              {"en" <> _, _} -> 0
              {nil, _} -> 1
              _ -> 2
            end)

          {p, Input.text(v, 500)}
      end
    end)
  end

  defp key(iri, _, _) when is_binary(iri), do: iri

  # A blank node has no name that lasts, so it is known by what it says. One that says only its kind cannot be told from another.
  defp key({:blank, _}, type, po) do
    says =
      for {p, o} <- po, p != @rdf <> "type", not match?({:blank, _}, o), do: {p, o}

    if says != [] do
      hash = :crypto.hash(:sha256, :erlang.term_to_binary({type, Enum.sort(says)}, [:deterministic]))
      @here <> "blank:" <> binary_part(Base.encode16(hash, case: :lower), 0, 24)
    end
  end

  defp value({:literal, text, _, type}) do
    text = Input.text(text)

    case type do
      @xsd <> "boolean" when text in ["true", "1"] ->
        true

      @xsd <> "boolean" when text in ["false", "0"] ->
        false

      @xsd <> t when t in ~w(integer int long short byte nonNegativeInteger positiveInteger) ->
        number(Integer.parse(text), text)

      @xsd <> t when t in ~w(decimal double float) ->
        number(Float.parse(text), text)

      _ ->
        text
    end
  end

  # a number that JSON keeps as it is; else the text
  defp number({n, ""}, _) when abs(n) < 9_007_199_254_740_992, do: n
  defp number(_, text), do: text

  ## The links

  defp link({p, {:literal, _, _, _}}, _, _, _, acc) when is_binary(p), do: acc

  defp link({p, o}, from, things, kinds, {links, left}) do
    to = things[o]

    found =
      case p do
        @here <> "term:" <> name -> List.wrap(kinds.named[{"link", URI.decode(name)}])
        _ -> kinds.links[Map.get(@aliases, p, p)] || []
      end

    cond do
      # a type that is itself a thing, such as a concept, is linked to
      p == @rdf <> "type" and to == nil ->
        {links, left}

      found == [] ->
        {links, %{left | predicate: [short(p) | left.predicate]}}

      to == nil ->
        {links, %{left | outside: [short(p) | left.outside]}}

      true ->
        fit = Enum.filter(found, &joins?(&1, from["type"], to["type"], kinds.parents))

        case Enum.filter(fit, &agrees?(&1, p)) ++ fit do
          [term | _] ->
            link = %{
              "source" => [from["type"], from["key"]],
              "relation" => term["name"],
              "target" => [to["type"], to["key"]]
            }

            {[link | links], left}

          [] ->
            {links, %{left | ends: ["#{short(p)} from #{from["type"]} to #{to["type"]}" | left.ends]}}
        end
    end
  end

  defp joins?(%{"ends" => []}, _, _, _), do: true

  defp joins?(%{"ends" => ends}, a, b, parents) do
    Enum.any?(ends, fn [s, t] -> (s == nil or s in up(a, parents)) and (t == nil or t in up(b, parents)) end)
  end

  ## In words

  defp short_name(iri), do: iri |> String.split(["#", "/", ":"], trim: true) |> List.last() || iri

  # as a person would write an IRI: the last of it, after the last but one
  defp short({:blank, _}), do: "a blank node"

  defp short(iri),
    do: iri |> String.split(["#", "/"], trim: true) |> Enum.take(-2) |> Enum.join("/") |> String.slice(0, 80)
end

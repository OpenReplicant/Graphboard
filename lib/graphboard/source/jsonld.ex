defmodule Graphboard.Source.JSONLD do
  @moduledoc """
  JSON-LD read into triples as `Graphboard.RDF` gives them, as far as it can be read without fetching anything: expanded form, and
  compact form whose `@context` is in the file (prefixes, `@vocab`, `@base`, `@language`, terms with `@id`, `@type`, `@language`,
  `@container`). A context that is an address, and `@import`, `@reverse`, `@nest`, `@included`, scoped contexts and containers other
  than `@list` and `@set` are refused, not skipped: what they say would be read wrongly.
  """

  @rdf "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  @xsd "http://www.w3.org/2001/XMLSchema#"
  @triples 300_000
  @deep 100

  @doc "`{:ok, triples}` or `{:error, why}`; `base` is for relative IRIs."
  def read(text, base) do
    case JSON.decode(text) do
      {:ok, data} when is_map(data) or is_list(data) ->
        st = %{triples: [], n: 0, blank: 0}
        context = %{terms: %{}, vocab: nil, base: base, language: nil}
        {_, st} = values(data, context, nil, st, 0)
        {:ok, Enum.reverse(st.triples)}

      _ ->
        {:error, "not JSON"}
    end
  catch
    {:jsonld, why} -> {:error, why}
  end

  defp no(why), do: throw({:jsonld, why})

  # the objects that a value stands for, with what was said of them added to the triples
  defp values(_, _, _, _, depth) when depth > @deep, do: no("it is nested too deeply")

  defp values(list, c, term, st, depth) when is_list(list) do
    {all, st} = Enum.map_reduce(list, st, &values(&1, c, term, &2, depth + 1))
    {Enum.concat(all), st}
  end

  defp values(nil, _, _, st, _), do: {[], st}

  defp values(%{"@value" => value} = v, c, _, st, _) do
    type = v["@type"] && iri(v["@type"], c, true)
    {List.wrap(literal(value, type, v["@language"])), st}
  end

  defp values(%{"@list" => items}, c, term, st, depth) do
    {objects, st} = values(items, c, term, st, depth + 1)
    list(objects, st)
  end

  defp values(%{"@set" => items}, c, term, st, depth), do: values(items, c, term, st, depth + 1)

  defp values(map, c, _, st, depth) when is_map(map) do
    {subject, st} = node_of(map, c, st, depth + 1)
    {List.wrap(subject), st}
  end

  # a plain value, as the term's definition says it is to be taken
  defp values(value, c, term, st, _) do
    definition = c.terms[term] || %{}

    object =
      cond do
        is_binary(value) and definition["@type"] == "@id" ->
          named(iri(value, c, false))

        is_binary(value) and definition["@type"] == "@vocab" ->
          named(iri(value, c, true))

        true ->
          literal(value, definition["@type"], Map.get(definition, "@language", c.language))
      end

    {List.wrap(object), st}
  end

  defp literal(value, type, language) when is_binary(value),
    do: {:literal, value, if(type == nil, do: language), type}

  defp literal(value, type, _) when is_boolean(value),
    do: {:literal, to_string(value), nil, type || @xsd <> "boolean"}

  defp literal(value, type, _) when is_integer(value),
    do: {:literal, to_string(value), nil, type || @xsd <> "integer"}

  defp literal(value, type, _) when is_float(value),
    do: {:literal, to_string(value), nil, type || @xsd <> "double"}

  # JSON as a value (`@json`)
  defp literal(value, _, _), do: {:literal, JSON.encode!(value), nil, @rdf <> "JSON"}

  # `{subject, state}` of a node object; one that is only a graph has none
  defp node_of(map, c, st, depth) do
    c = context(c, map["@context"], 0)
    keys = Map.new(Map.delete(map, "@context"), fn {k, v} -> {keyword(k, c), {k, v}} end)

    for k <- ~w(@reverse @nest @included @index), Map.has_key?(keys, k), do: no("#{k} is not read")

    case keys do
      %{"@graph" => {_, graph}} when map_size(keys) == 1 ->
        {_, st} = values(graph, c, nil, st, depth + 1)
        {nil, st}

      _ ->
        {subject, st} =
          case keys["@id"] do
            {_, "_:" <> label} -> {{:blank, "_" <> label}, st}
            {_, id} when is_binary(id) -> {iri(id, c, false), st}
            _ -> blank(st)
          end

        st =
          case keys["@graph"] do
            {_, graph} -> values(graph, c, nil, st, depth + 1) |> elem(1)
            nil -> st
          end

        types = if t = keys["@type"], do: List.wrap(elem(t, 1)), else: []

        st =
          for t <- types, is_binary(t), type = iri(t, c, true), type != nil, reduce: st do
            st -> put(st, {subject, @rdf <> "type", named(type)})
          end

        st =
          for {key, {written, value}} <- keys, not String.starts_with?(key, "@"), reduce: st do
            st -> property(written, value, subject, c, st, depth)
          end

        {subject, st}
    end
  end

  defp property(term, value, subject, c, st, depth) do
    case iri(term, c, true) do
      nil ->
        st

      predicate ->
        value =
          if "@list" in List.wrap(c.terms[term]["@container"]) and not match?(%{"@list" => _}, value),
            do: %{"@list" => value},
            else: value

        {objects, st} = values(value, c, term, st, depth + 1)

        # a term that is not an IRI says nothing in RDF
        if String.contains?(predicate, ":"),
          do: Enum.reduce(objects, st, &put(&2, {subject, predicate, &1})),
          else: st
    end
  end

  # `@id` and `@type` may be written by another name that the context gives them
  defp keyword("@" <> _ = k, _), do: k

  defp keyword(k, c) do
    case c.terms[k] do
      %{"@id" => "@" <> _ = keyword} -> keyword
      _ -> k
    end
  end

  defp context(c, nil, _), do: c
  defp context(_, _, n) when n > 20, do: no("its contexts are nested too deeply")
  defp context(c, list, n) when is_list(list), do: Enum.reduce(list, c, &context(&2, &1, n + 1))

  defp context(_, address, _) when is_binary(address),
    do:
      no(
        "its @context is elsewhere (#{String.slice(address, 0, 100)}), and nothing is fetched: give it expanded, or with the context in the file"
      )

  defp context(c, given, _) when is_map(given) do
    if given["@import"], do: no("@import is not read, since nothing is fetched")

    c = %{
      c
      | base: if(b = given["@base"], do: b, else: c.base),
        vocab: Map.get(given, "@vocab", c.vocab),
        language: Map.get(given, "@language", c.language)
    }

    terms =
      for {term, definition} <- given, not String.starts_with?(term, "@"), reduce: c.terms do
        terms ->
          definition =
            case definition do
              d when is_binary(d) or d == nil -> %{"@id" => d}
              %{} = d -> d
              _ -> no("the context says of #{String.slice(term, 0, 60)} what is not understood")
            end

          for k <- ~w(@reverse @context @nest), Map.has_key?(definition, k), do: no("#{k} is not read")

          containers = List.wrap(definition["@container"])
          if containers -- ~w(@list @set) != [], do: no("a container that is not a list or a set is not read")

          Map.put(terms, term, definition)
      end

    c = %{c | terms: terms}

    # `@type` of a definition is itself a term or a compact IRI
    %{
      c
      | terms:
          Map.new(terms, fn
            {t, %{"@type" => type} = d} when is_binary(type) -> {t, %{d | "@type" => iri(type, c, true) || type}}
            other -> other
          end)
    }
  end

  defp context(_, _, _), do: no("its @context is not understood")

  # a term, a compact IRI, or an IRI; `vocabulary?` for what stands where a term may (a predicate, a type)
  defp iri(value, c, vocabulary?, seen \\ 0)
  defp iri(_, _, _, seen) when seen > 20, do: no("its context goes in a circle")
  defp iri("@" <> _ = keyword, _, _, _), do: keyword

  defp iri(value, c, vocabulary?, seen) when is_binary(value) do
    case vocabulary? && Map.fetch(c.terms, value) do
      {:ok, %{"@id" => nil}} ->
        nil

      {:ok, %{"@id" => id}} when id != value ->
        iri(id, c, true, seen + 1)

      _ ->
        case String.split(value, ":", parts: 2) do
          ["_", _] ->
            value

          [prefix, rest] ->
            case c.terms[prefix] do
              %{"@id" => namespace} when is_binary(namespace) ->
                if String.starts_with?(rest, "//"), do: value, else: iri(namespace, c, true, seen + 1) <> rest

              _ ->
                value
            end

          _ when vocabulary? and is_binary(c.vocab) ->
            c.vocab <> value

          _ when vocabulary? ->
            value

          _ ->
            relative(value, c.base)
        end
    end
  end

  defp iri(_, _, _, _), do: no("an @id, @type or term is not a text")

  defp named(nil), do: nil
  defp named("_:" <> label), do: {:blank, "_" <> label}
  defp named(iri), do: iri

  defp relative("", base), do: base
  defp relative("#" <> _ = fragment, base), do: (base |> String.split("#") |> hd()) <> fragment

  defp relative(value, base) do
    base |> URI.merge(value) |> URI.to_string()
  rescue
    ArgumentError -> base <> value
  end

  defp list(objects, st) do
    {head, st} =
      objects
      |> Enum.reverse()
      |> Enum.reduce({@rdf <> "nil", st}, fn item, {tail, st} ->
        {cell, st} = blank(st)
        {cell, st |> put({cell, @rdf <> "first", item}) |> put({cell, @rdf <> "rest", tail})}
      end)

    {[head], st}
  end

  defp blank(st), do: {{:blank, st.blank + 1}, %{st | blank: st.blank + 1}}

  defp put(%{n: n}, _) when n >= @triples, do: no("the file has more than #{@triples} triples")
  defp put(st, triple), do: %{st | triples: [triple | st.triples], n: st.n + 1}
end

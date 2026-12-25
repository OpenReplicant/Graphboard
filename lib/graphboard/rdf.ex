defmodule Graphboard.RDF do
  @moduledoc """
  RDF as this program needs it: Turtle and RDF/XML read into triples, and Turtle written. JSON-LD is not read.

  A triple is `{subject, predicate, object}`. An IRI is a text, a blank node `{:blank, name}`, a literal
  `{:literal, text, language, datatype}`. A list (`( … )`) is written out as `rdf:first` and `rdf:rest`.

  Nothing is fetched while a file is read, and no atom is made of what is in it, which is why Turtle is read here: RDF.ex makes one of
  every prefix. XML is read with Saxy, which skips the DTD; only entities that the file declares itself, as plain text, are put in.
  """

  @rdf "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
  @xsd "http://www.w3.org/2001/XMLSchema#"
  @triples 300_000
  @deep 100

  @doc """
  `{:ok, triples}` or `{:error, why}`. Options: `:format` (`"turtle"` or `"xml"`; else told by how the file begins), `:base` (the
  file's own address, for relative IRIs) and `:most`, the most triples.
  """
  def read(data, opts \\ []) do
    data = String.trim_leading(data, "\uFEFF")
    base = opts[:base] || ""
    most = opts[:most] || @triples

    cond do
      not String.valid?(data) -> {:error, "the file is not UTF-8"}
      (opts[:format] || format(data)) == "xml" -> xml(data, base, most)
      true -> turtle(data, base, most)
    end
  catch
    {:rdf, why} -> {:error, why}
  end

  @doc "`\"xml\"` or `\"turtle\"`, by how the file begins."
  def format(data) do
    if data
       |> binary_slice(0, 2_000)
       |> String.replace_invalid()
       |> String.trim_leading()
       |> String.match?(~r/\A<(\?xml|!DOCTYPE|!--|rdf:RDF)/),
       do: "xml",
       else: "turtle"
  end

  # -- Turtle

  defp turtle(data, base, most) do
    state = %{base: base, prefixes: %{}, triples: [], n: 0, blank: 0, most: most, deep: 0}

    try do
      {:ok, statements(skip(data), state).triples |> Enum.reverse()}
    catch
      {:at, rest, why} ->
        before = binary_part(data, 0, byte_size(data) - byte_size(rest))
        {:error, "not Turtle that is understood: #{why}, in line #{length(:binary.matches(before, "\n")) + 1}"}
    end
  end

  defp statements("", st), do: st

  defp statements(text, st) do
    {rest, st} = statement(text, st)
    statements(skip(rest), st)
  end

  defp skip(<<c, rest::binary>>) when c in [?\s, ?\t, ?\r, ?\n], do: skip(rest)

  defp skip(<<?#, rest::binary>>) do
    case :binary.split(rest, "\n") do
      [_, rest] -> skip(rest)
      [_] -> ""
    end
  end

  defp skip(text), do: text

  defp statement("@prefix" <> rest, st), do: rest |> skip() |> prefix(st) |> dot()
  defp statement("@base" <> rest, st), do: rest |> skip() |> base(st) |> dot()

  # as SPARQL writes them: no dot, in any case of letters
  defp statement(<<word::binary-6, c, rest::binary>> = text, st) when c in [?\s, ?\t, ?\r, ?\n] do
    if String.downcase(word, :ascii) == "prefix", do: prefix(skip(rest), st), else: sparql_base(text, st)
  end

  defp statement(text, st), do: sparql_base(text, st)

  defp sparql_base(<<word::binary-4, c, rest::binary>> = text, st) when c in [?\s, ?\t, ?\r, ?\n, ?<] do
    if String.downcase(word, :ascii) == "base",
      do: base(skip(<<c, rest::binary>>), st),
      else: triples(text, st)
  end

  defp sparql_base(text, st), do: triples(text, st)

  defp prefix(text, st) do
    case name(text) do
      {name, rest} ->
        case String.split(name, ":") do
          [prefix, ""] ->
            {iri, rest} = iriref(skip(rest), st)
            {rest, %{st | prefixes: Map.put(st.prefixes, prefix, iri)}}

          _ ->
            fail(text, "a prefix ends with a colon")
        end
    end
  end

  defp base(text, st) do
    {iri, rest} = iriref(text, st)
    {rest, %{st | base: iri}}
  end

  defp dot({rest, st}), do: {expect(skip(rest), ?.), st}

  defp expect(<<c, rest::binary>>, c), do: rest
  defp expect(text, c), do: fail(text, "`#{<<c>>}` is missing")

  defp fail(rest, why), do: throw({:at, rest, why})

  defp triples("[" <> _ = text, st) do
    {subject, rest, st} = node_of(text, st)

    case skip(rest) do
      "." <> rest -> {rest, st}
      rest -> rest |> predicates(subject, st) |> dot()
    end
  end

  defp triples(text, st) do
    case node_of(text, st) do
      {{:literal, _, _, _}, _, _} -> fail(text, "a subject cannot be a literal")
      {subject, rest, st} -> skip(rest) |> predicates(subject, st) |> dot()
    end
  end

  defp predicates(text, subject, st) do
    {verb, rest, st} = verb(text, st)
    {rest, st} = objects(skip(rest), subject, verb, st)
    more(rest, subject, st)
  end

  defp more(text, subject, st) do
    case skip(text) do
      ";" <> rest ->
        case skip(rest) do
          <<c, _::binary>> = rest when c in [?., ?], ?;] -> more(rest, subject, st)
          rest -> predicates(rest, subject, st)
        end

      rest ->
        {rest, st}
    end
  end

  defp objects(text, subject, verb, st) do
    {object, rest, st} = node_of(text, st)
    st = put(st, {subject, verb, object})

    case skip(rest) do
      "," <> rest -> objects(skip(rest), subject, verb, st)
      rest -> {rest, st}
    end
  end

  defp put(%{n: n, most: most}, _) when n >= most, do: throw({:rdf, "the file has more than #{most} triples"})
  defp put(st, triple), do: %{st | triples: [triple | st.triples], n: st.n + 1}

  defp verb(<<?a, c, rest::binary>>, st) when c in [?\s, ?\t, ?\r, ?\n, ?<, ?[],
    do: {@rdf <> "type", <<c, rest::binary>>, st}

  defp verb(text, st) do
    case node_of(text, st) do
      {iri, rest, st} when is_binary(iri) -> {iri, rest, st}
      _ -> fail(text, "a predicate is an IRI")
    end
  end

  # one thing that can be a subject or an object
  defp node_of("<<" <> _ = text, _), do: fail(text, "quoted triples (RDF-star) are not read")

  defp node_of("<" <> _ = text, st) do
    {iri, rest} = iriref(text, st)
    {iri, rest, st}
  end

  defp node_of("[" <> rest, st) do
    {blank, st} = blank(deeper(st, rest))

    case skip(rest) do
      "]" <> rest ->
        {blank, rest, shallower(st)}

      rest ->
        {rest, st} = predicates(rest, blank, st)
        {blank, expect(skip(rest), ?]), shallower(st)}
    end
  end

  defp node_of("(" <> rest, st), do: items(skip(rest), [], deeper(st, rest))

  defp node_of("_:" <> rest, st) do
    case name(rest) do
      {"", _} -> fail(rest, "a blank node has a name")
      {name, rest} -> {{:blank, "_" <> name}, rest, st}
    end
  end

  defp node_of(<<q::binary-3, rest::binary>>, st) when q in [~s("""), "'''"], do: literal(long(rest, q, []), st)
  defp node_of(<<q, rest::binary>>, st) when q in [?", ?'], do: literal(short(rest, q, []), st)

  defp node_of(<<c, _::binary>> = text, st) when c in ?0..?9 or c in [?+, ?-] or c == ?. do
    case Regex.run(~r/\A[+-]?(?:\d+(?:\.\d+)?(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)/, binary_slice(text, 0, 100)) do
      [number] ->
        type =
          cond do
            number =~ ~r/[eE]/ -> "double"
            number =~ "." -> "decimal"
            true -> "integer"
          end

        {{:literal, number, nil, @xsd <> type},
         binary_part(text, byte_size(number), byte_size(text) - byte_size(number)), st}

      nil ->
        fail(text, "something is not expected here")
    end
  end

  defp node_of(text, st) do
    case name(text) do
      {"", _} ->
        fail(text, "something is not expected here")

      {word, rest} when word in ["true", "false"] ->
        {{:literal, word, nil, @xsd <> "boolean"}, rest, st}

      {name, rest} ->
        with [prefix, local] <- String.split(name, ":", parts: 2),
             %{^prefix => ns} <- st.prefixes do
          {ns <> String.replace(local, ~r/\\(.)/, "\\1"), rest, st}
        else
          _ -> fail(text, "the prefix of `#{String.slice(name, 0, 60)}` is not declared")
        end
    end
  end

  defp items(")" <> rest, items, st) do
    {head, st} =
      items
      |> Enum.reduce({@rdf <> "nil", st}, fn item, {tail, st} ->
        {cell, st} = blank(st)
        {cell, st |> put({cell, @rdf <> "first", item}) |> put({cell, @rdf <> "rest", tail})}
      end)

    {head, rest, shallower(st)}
  end

  defp items("", _, _), do: fail("", "a list is not closed")

  defp items(text, items, st) do
    {item, rest, st} = node_of(text, st)
    items(skip(rest), [item | items], st)
  end

  defp deeper(%{deep: d}, text) when d >= @deep, do: fail(text, "it is nested too deeply")
  defp deeper(st, _), do: %{st | deep: st.deep + 1}
  defp shallower(st), do: %{st | deep: st.deep - 1}

  defp blank(st), do: {{:blank, st.blank + 1}, %{st | blank: st.blank + 1}}

  # a prefixed name, or a word: letters of any script, digits and a few signs; a dot at its end ends the statement
  # the dots are left in the rest without joining it anew, which would copy the whole of what is left of the file each time
  defp name(text) do
    size = name_size(text, 0)
    size = byte_size(String.trim_trailing(binary_part(text, 0, size), "."))
    <<name::binary-size(size), rest::binary>> = text
    {name, rest}
  end

  defp name_size(text, n) do
    case text do
      <<_::binary-size(n), ?\\, _, _::binary>> ->
        name_size(text, n + 2)

      <<_::binary-size(n), c, _::binary>>
      when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c in [?_, ?-, ?., ?:, ?%] or c >= 128 ->
        name_size(text, n + 1)

      _ ->
        n
    end
  end

  defp iriref("<" <> rest, st) do
    case :binary.split(rest, ">") do
      [iri, after_it] ->
        if String.match?(iri, ~r/[\s<"{}|^`]/), do: fail(rest, "there is no IRI like that")
        {resolve(unescape(iri), st.base), after_it}

      _ ->
        fail(rest, "an IRI is not closed")
    end
  end

  defp iriref(text, _), do: fail(text, "an IRI is expected")

  defp short(text, q, parts) do
    case :binary.match(text, [<<q>>, "\\", "\n"]) do
      {at, 1} ->
        <<before::binary-size(at), c, rest::binary>> = text

        case c do
          ^q -> {IO.iodata_to_binary([parts, before]), rest}
          ?\\ -> escaped(rest, &short(&1, q, [parts, before, &2]))
          ?\n -> fail(text, "a text is not closed on its line")
        end

      :nomatch ->
        fail(text, "a text is not closed")
    end
  end

  defp long(text, q, parts) do
    case :binary.match(text, [q, "\\"]) do
      {at, 1} ->
        <<before::binary-size(at), ?\\, rest::binary>> = text
        escaped(rest, &long(&1, q, [parts, before, &2]))

      {at, 3} ->
        <<before::binary-size(at), _::binary-3, rest::binary>> = text
        closing(rest, q, [parts, before])

      :nomatch ->
        fail(text, "a long text is not closed")
    end
  end

  # up to two quotation marks may be the text's last
  defp closing(<<c, rest::binary>>, <<c, _::binary>> = q, parts), do: closing(rest, q, [parts, c])
  defp closing(rest, _, parts), do: {IO.iodata_to_binary(parts), rest}

  defp escaped(<<c, rest::binary>>, go) when c in [?t, ?b, ?n, ?r, ?f, ?", ?', ?\\],
    do: go.(rest, Map.get(%{?t => "\t", ?b => "\b", ?n => "\n", ?r => "\r", ?f => "\f"}, c, <<c>>))

  defp escaped(<<?u, hex::binary-4, rest::binary>>, go), do: go.(rest, point(hex, rest))
  defp escaped(<<?U, hex::binary-8, rest::binary>>, go), do: go.(rest, point(hex, rest))
  defp escaped(rest, _), do: fail(rest, "there is no such escape")

  defp point(hex, rest) do
    with {n, ""} <- Integer.parse(hex, 16), true <- n in 0..0xD7FF or n in 0xE000..0x10FFFF do
      <<n::utf8>>
    else
      _ -> fail(rest, "there is no such character")
    end
  end

  defp unescape(text) do
    Regex.replace(~r/\\u([0-9A-Fa-f]{4})|\\U([0-9A-Fa-f]{8})/, text, fn _, short, long ->
      point(if(short == "", do: long, else: short), "")
    end)
  end

  defp literal({text, "@" <> rest}, st) do
    case Regex.run(~r/\A[a-zA-Z]+(-[a-zA-Z0-9]+)*/, binary_slice(rest, 0, 40)) do
      [lang | _] ->
        {{:literal, text, lang, nil}, binary_part(rest, byte_size(lang), byte_size(rest) - byte_size(lang)), st}

      nil ->
        fail(rest, "a language is missing")
    end
  end

  defp literal({text, "^^" <> rest}, st) do
    case node_of(rest, st) do
      {type, rest, st} when is_binary(type) -> {{:literal, text, nil, type}, rest, st}
      _ -> fail(rest, "a datatype is an IRI")
    end
  end

  defp literal({text, rest}, st), do: {{:literal, text, nil, nil}, rest, st}

  defp resolve(iri, base) do
    cond do
      iri =~ ~r/\A[a-zA-Z][a-zA-Z0-9+.\-]*:/ -> iri
      base == "" -> iri
      iri == "" -> base |> String.split("#") |> hd()
      String.starts_with?(iri, "#") -> (base |> String.split("#") |> hd()) <> iri
      true -> merge(base, iri)
    end
  end

  defp merge(base, iri) do
    base |> URI.merge(iri) |> URI.to_string()
  rescue
    ArgumentError -> base <> iri
  end

  # -- RDF/XML

  @xml "http://www.w3.org/XML/1998/namespace"

  defp xml(data, base, most) do
    entities =
      for [_, name, a | b] <-
            Regex.scan(
              ~r/<!ENTITY\s+([A-Za-z_][\w.\-]*)\s+(?:"([^"<&]{0,2000})"|'([^'<&]{0,2000})')\s*>/,
              doctype(data)
            ),
          into: %{},
          do: {name, List.first(b) || a}

    case Saxy.SimpleForm.parse_string(data, expand_entity: {__MODULE__, :entity, [entities]}) do
      {:ok, {_, _, children} = root} ->
        st = %{base: base, ns: %{"xml" => @xml}, lang: nil, triples: [], n: 0, blank: 0, most: most, deep: 0}
        {iri, inner} = named(root, st)

        st =
          if iri == @rdf <> "RDF" do
            children |> elements() |> Enum.reduce(st, fn e, st -> elem(node_element(e, inner, st), 1) end)
          else
            elem(node_element(root, st, st), 1)
          end

        {:ok, Enum.reverse(st.triples)}

      {:error, e} ->
        {:error, "not XML: #{e |> Exception.message() |> String.slice(0, 200)}"}
    end
  end

  defp doctype(data) do
    case Regex.run(~r/<!DOCTYPE[^\[>]*\[(.*?)\]\s*>/s, binary_slice(data, 0, 100_000) |> String.replace_invalid()) do
      [_, inner] -> inner
      nil -> ""
    end
  end

  @doc false
  def entity(name, entities), do: Map.get(entities, name, "&#{name};")

  defp elements(children), do: Enum.filter(children, &is_tuple/1)
  defp text(children), do: children |> Enum.filter(&is_binary/1) |> IO.iodata_to_binary()

  # the element's IRI, and the state as it is inside it: its namespaces, base and language
  defp named({name, attrs, _}, st) do
    st =
      Enum.reduce(attrs, st, fn
        {"xmlns", ns}, st -> put_in(st.ns[""], ns)
        {"xmlns:" <> p, ns}, st -> put_in(st.ns[p], ns)
        {"xml:base", b}, st -> %{st | base: resolve(b, st.base)}
        {"xml:lang", l}, st -> %{st | lang: if(l != "", do: l)}
        _, st -> st
      end)

    {expanded(name, st, ""), st}
  end

  defp expanded(name, st, unprefixed) do
    {prefix, local} =
      case String.split(name, ":", parts: 2) do
        [local] -> {unprefixed, local}
        [p, local] -> {p, local}
      end

    case st.ns do
      %{^prefix => ns} -> ns <> local
      _ when prefix == "" -> local
      _ -> throw({:rdf, "not RDF/XML: the prefix #{String.slice(prefix, 0, 40)} is not declared"})
    end
  end

  # the attributes that say something, by their IRIs
  defp said({_, attrs, _}, st) do
    for {name, value} <- attrs, name != "xmlns", not String.starts_with?(name, ["xmlns:", "xml:"]), into: %{} do
      # `about` and its kind are written without a prefix in old files
      iri = if name in ~w(about resource ID nodeID datatype parseType), do: @rdf <> name, else: expanded(name, st, "")
      {iri, value}
    end
  end

  # `{subject, state}` of an element that describes something
  defp node_element(element, outer, st) do
    {type, inner} = named(element, %{st | ns: outer.ns, base: outer.base, lang: outer.lang})
    attrs = said(element, inner)
    st = %{deeper_xml(st) | blank: st.blank}

    {subject, st} =
      cond do
        v = attrs[@rdf <> "about"] -> {resolve(v, inner.base), st}
        v = attrs[@rdf <> "ID"] -> {resolve("#" <> v, inner.base), st}
        v = attrs[@rdf <> "nodeID"] -> {{:blank, "_" <> v}, st}
        true -> blank(st)
      end

    st = if type == @rdf <> "Description", do: st, else: put(st, {subject, @rdf <> "type", type})
    st = property_attributes(st, subject, attrs, inner)
    st = properties(elements(elem(element, 2)), subject, inner, st)
    {subject, %{st | deep: st.deep - 1}}
  end

  defp deeper_xml(%{deep: d}) when d >= @deep, do: throw({:rdf, "the XML is nested too deeply"})
  defp deeper_xml(st), do: %{st | deep: st.deep + 1}

  defp property_attributes(st, subject, attrs, inner) do
    Enum.reduce(attrs, st, fn
      {@rdf <> "type", v}, st -> put(st, {subject, @rdf <> "type", resolve(v, inner.base)})
      {@rdf <> _, _}, st -> st
      {p, v}, st -> put(st, {subject, p, {:literal, v, inner.lang, nil}})
    end)
  end

  defp properties(elements, subject, outer, st) do
    {st, _} =
      Enum.reduce(elements, {st, 1}, fn element, {st, li} ->
        {p, inner} = named(element, %{st | ns: outer.ns, base: outer.base, lang: outer.lang})
        {p, li} = if p == @rdf <> "li", do: {@rdf <> "_#{li}", li + 1}, else: {p, li}
        {property(element, p, subject, inner, st), li}
      end)

    st
  end

  defp property({_, _, children} = element, p, subject, inner, st) do
    attrs = said(element, inner)
    nested = elements(children)
    parse = attrs[@rdf <> "parseType"]
    other = Map.drop(attrs, for(a <- ~w(resource nodeID datatype parseType ID), do: @rdf <> a))

    cond do
      parse == "Resource" ->
        {blank, st} = blank(st)
        st = put(st, {subject, p, blank}) |> deeper_xml()
        st = properties(nested, blank, inner, st)
        %{st | deep: st.deep - 1}

      parse == "Collection" ->
        {items, st} = Enum.map_reduce(nested, st, &node_element(&1, inner, &2))

        {head, st} =
          items
          |> Enum.reverse()
          |> Enum.reduce({@rdf <> "nil", st}, fn item, {tail, st} ->
            {cell, st} = blank(st)
            {cell, st |> put({cell, @rdf <> "first", item}) |> put({cell, @rdf <> "rest", tail})}
          end)

        put(st, {subject, p, head})

      parse != nil ->
        put(st, {subject, p, {:literal, text(children), nil, @rdf <> "XMLLiteral"}})

      v = attrs[@rdf <> "resource"] ->
        object = resolve(v, inner.base)
        st |> put({subject, p, object}) |> property_attributes(object, other, inner)

      v = attrs[@rdf <> "nodeID"] ->
        put(st, {subject, p, {:blank, "_" <> v}})

      nested != [] ->
        {object, st} = node_element(hd(nested), inner, st)
        put(st, {subject, p, object})

      other != %{} ->
        {blank, st} = blank(st)
        st |> put({subject, p, blank}) |> property_attributes(blank, other, inner)

      true ->
        type = attrs[@rdf <> "datatype"]

        put(st, {subject, p, {:literal, text(children), if(!type, do: inner.lang), type && resolve(type, inner.base)}})
    end
  end

  # -- writing

  @prefixes [
    {"rdf", @rdf},
    {"rdfs", "http://www.w3.org/2000/01/rdf-schema#"},
    {"owl", "http://www.w3.org/2002/07/owl#"},
    {"skos", "http://www.w3.org/2004/02/skos/core#"},
    {"dcterms", "http://purl.org/dc/terms/"},
    {"xsd", @xsd}
  ]

  @doc "Turtle of triples, those of one subject together. A text is an IRI, `{:literal, …}` a literal, `{:blank, number}` a blank node."
  def write(triples) do
    head = for {p, ns} <- @prefixes, do: ["@prefix ", p, ": <", ns, "> .\n"]

    body =
      triples
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.sort()
      |> Enum.map(fn {s, triples} ->
        lines =
          for {_, p, o} <- Enum.uniq(triples),
              do: ["  ", if(p == @rdf <> "type", do: "a", else: written(p)), " ", written(o)]

        ["\n", written(s), "\n", Enum.intersperse(lines, " ;\n"), " .\n"]
      end)

    IO.iodata_to_binary([head, body])
  end

  defp written({:blank, n}) when is_integer(n), do: "_:b#{n}"

  defp written({:literal, text, lang, type}) do
    quoted = [?", Regex.replace(~r/[\x00-\x1F"\\\x7F]/, text, &escape/1), ?"]

    cond do
      lang -> [quoted, "@", Regex.replace(~r/[^a-zA-Z0-9\-]/, lang, "")]
      type -> [quoted, "^^", written(type)]
      true -> quoted
    end
  end

  defp written(iri) do
    Enum.find_value(@prefixes, fn {p, ns} ->
      with true <- String.starts_with?(iri, ns),
           local = binary_part(iri, byte_size(ns), byte_size(iri) - byte_size(ns)),
           true <- local =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/ do
        [p, ":", local]
      else
        _ -> nil
      end
    end) ||
      [?<, Regex.replace(~r/[\x00-\x20<>"{}|^`\\]/, iri, fn <<c>> -> "\\u" <> hex(c) end), ?>]
  end

  defp escape("\""), do: "\\\""
  defp escape("\\"), do: "\\\\"
  defp escape("\n"), do: "\\n"
  defp escape("\r"), do: "\\r"
  defp escape("\t"), do: "\\t"
  defp escape(<<c>>), do: "\\u" <> hex(c)
  defp hex(c), do: c |> Integer.to_string(16) |> String.pad_leading(4, "0")
end

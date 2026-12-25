defmodule Graphboard.Source.Folder.Contacts do
  @moduledoc """
  The cards of a contacts file (.vcf): vCard 4.0 (RFC 6350) and 3.0 (RFC 2426). A card is a person or an organisation (`KIND`), with its
  name, addresses, telephone numbers, organisation, title and what else is words. Pictures and keys are not read, and of vCard 2.1 not what it
  encodes its own way. No model.
  """
  alias Graphboard.Source.Folder.{Lines, Mail}

  @cards 5_000
  @values 10

  @doc """
  What stands for the cards of the folder `NAME/` in the graph: `{things, links, people}`, from `[{key of the file, card}]`. A card with addresses
  is an `Author` for each of them, known by the address as in mails: the same one. `people` are those, each `%{name, address, card?}`. One
  without an address is known by its file and name. An organisation that a card names is an `Author` too, and the person is `part_of` it.
  """
  def stated(cards, folder) do
    cards =
      Enum.map(cards, fn {file, card} -> Map.put(card, :key, List.first(card.addresses) || "#{file}##{card.name}") end)

    cards = Enum.reject(cards, & &1.group?)
    organisations = for %{organisation?: true} = c <- cards, into: %{}, do: {String.downcase(c.name), c.key}

    named =
      for c <- cards, o <- c.organisations, into: %{} do
        {String.downcase(o), {organisations[String.downcase(o)] || "#{folder}#organisation/#{String.downcase(o)}", o}}
      end

    author = fn key, name, props -> %{"type" => "Author", "key" => key, "name" => name, "props" => props} end
    kind = &if(&1, do: %{"kind" => "organisation"}, else: %{})

    things =
      for(%{addresses: []} = c <- cards, do: author.(c.key, c.name, kind.(c.organisation?))) ++
        for({wanted, {key, name}} <- named, !organisations[wanted], do: author.(key, name, kind.(true)))

    links =
      for c <- cards, o <- c.organisations, uniq: true do
        {key, _} = named[String.downcase(o)]
        %{"source" => ["Author", c.key], "relation" => "part_of", "target" => ["Author", key]}
      end

    people =
      for c <- cards, a <- c.addresses, do: %{name: c.name, address: a, card?: true, organisation?: c.organisation?}

    {things, Enum.reject(links, &(&1["source"] == &1["target"])), people}
  end

  @doc "The words of the cards of a file, each under its name."
  def text(cards) do
    Enum.map_join(cards, "\n\n", fn c ->
      "## #{c.name}\n\n" <> Enum.map_join(c.facts, "\n", fn {k, v} -> "#{k}: #{v}" end)
    end)
  end

  @doc "`{:ok, cards, left}` or `{:error, why}`."
  def read(bytes) do
    with {:ok, lines, left} <- Lines.read(bytes) do
      {cards, open} = cards(lines, nil, [])
      {cards, more} = Enum.split(cards, @cards)
      built = Enum.map(cards, &card/1)
      {cards, why} = {built |> Enum.map(&elem(&1, 0)) |> Enum.reject(&is_nil/1), Enum.flat_map(built, &elem(&1, 1))}

      left =
        left ++
          if(more != [], do: ["only the first #{@cards} of #{@cards + length(more)} cards are read"], else: []) ++
          if(open, do: ["it breaks off before its end"], else: []) ++ why

      cond do
        cards != [] -> {:ok, cards, Enum.uniq(left)}
        true -> {:error, "it is broken, or there is no card with a name in it"}
      end
    end
  end

  # `{[card], broke off?}`, each the card's properties, newest first
  defp cards([], card, done), do: {Enum.reverse(done), card != nil}

  defp cards([{"BEGIN", _, kind} | rest], card, done) do
    if String.upcase(String.trim(kind)) == "VCARD", do: cards(rest, [], done), else: cards(rest, card, done)
  end

  defp cards([{"END", _, _} | rest], card, done) when card != nil, do: cards(rest, nil, [Enum.reverse(card) | done])
  defp cards([line | rest], card, done) when card != nil, do: cards(rest, [line | card], done)
  defp cards([_ | rest], card, done), do: cards(rest, card, done)

  defp card(lines) do
    encoded? = fn {_, params, _} -> String.upcase(params["ENCODING"] || "") == "QUOTED-PRINTABLE" end
    {encoded, lines} = Enum.split_with(lines, encoded?)
    by = Enum.group_by(lines, &elem(&1, 0), fn {_, params, value} -> {params, value} end)
    values = fn name -> by |> Map.get(name, []) |> Enum.map(&elem(&1, 1)) end
    texts = fn name -> values.(name) |> Enum.map(&(&1 |> Lines.unescape() |> line())) |> Enum.reject(&is_nil/1) end
    first = fn name -> name |> texts.() |> List.first() end

    # family, given, others, before, after
    from_n =
      with [n | _] <- values.("N") do
        [family, given, others, before, after_] = (Lines.parts(n, ";") ++ ["", "", "", "", ""]) |> Enum.take(5)
        line(Enum.join(Enum.reject([before, given, others, family, after_], &(&1 == "")), " "))
      else
        _ -> nil
      end

    orgs =
      for v <- values.("ORG"), [o | _] = units = Lines.parts(v, ";"), o = line(o), do: {String.slice(o, 0, 200), units}

    emails = preferred(Map.get(by, "EMAIL", []))

    addresses =
      emails |> Enum.map(&Mail.address(String.trim(Lines.unescape(&1)))) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    name = first.("FN") || from_n || (orgs != [] && elem(hd(orgs), 0)) || List.first(addresses)
    kind = String.downcase(first.("KIND") || first.("X-ADDRESSBOOKSERVER-KIND") || "individual")

    labelled = fn name, show ->
      for {params, v} <- by |> Map.get(name, []) |> Enum.take(@values), v = show.(v), v != nil, do: with_type(v, params)
    end

    plain = &(&1 |> Lines.unescape() |> line())

    postal =
      labelled.("ADR", fn v ->
        v |> Lines.parts(";") |> Enum.reject(&(&1 == "")) |> Enum.join(", ") |> line()
      end)

    facts =
      Enum.reject(
        [
          {"Also called", texts.("NICKNAME")},
          {"Organisation", for({_, units} <- orgs, do: units |> Enum.reject(&(&1 == "")) |> Enum.join(", "))},
          {"Title", texts.("TITLE")},
          {"Role", texts.("ROLE")},
          {"E-mail", addresses},
          {"Telephone", labelled.("TEL", &(&1 |> String.replace_prefix("tel:", "") |> plain.()))},
          {"Address", postal},
          {"Web", labelled.("URL", plain)},
          {"Birthday", texts.("BDAY")},
          {"Categories", texts.("CATEGORIES")},
          {"Members", texts.("MEMBER")},
          {"Note", texts.("NOTE")}
        ],
        fn {_, v} -> v == [] end
      )

    left =
      if(encoded != [], do: ["values written as quoted-printable (vCard 2.1) are not read"], else: []) ++
        if(length(addresses) > @values, do: ["only the first #{@values} addresses of a card are linked"], else: []) ++
        if(name in [nil, false], do: ["a card without a name is not read"], else: [])

    card =
      if name not in [nil, false] do
        %{
          name: String.slice(name, 0, 200),
          organisation?: kind == "org",
          group?: kind == "group",
          organisations: if(kind == "org", do: [], else: for({o, _} <- Enum.take(orgs, 3), do: o)),
          addresses: Enum.take(addresses, @values),
          facts: for({k, v} <- facts, do: {k, v |> Enum.take(@values) |> Enum.join("; ")})
        }
      end

    {card, left}
  end

  # the preferred one first: PREF=1 in 4.0, TYPE=pref in 3.0
  defp preferred(values) do
    values
    |> Enum.sort_by(fn {params, _} ->
      cond do
        pref = params["PREF"] -> with({n, _} <- Integer.parse(pref), do: n, else: (_ -> 100))
        String.downcase(params["TYPE"] || "") =~ "pref" -> 1
        true -> 101
      end
    end)
    |> Enum.map(&elem(&1, 1))
  end

  defp with_type(value, params) do
    case (params["TYPE"] || "")
         |> String.downcase()
         |> String.split(",", trim: true)
         |> Enum.reject(&(&1 in ["pref", "internet"])) do
      [] -> value
      types -> "#{value} (#{line(Enum.join(types, ", "))})"
    end
  end

  defp line(text) do
    case text |> String.replace(~r/\s+/u, " ") |> String.trim() |> String.slice(0, 2_000) do
      "" -> nil
      text -> text
    end
  end
end

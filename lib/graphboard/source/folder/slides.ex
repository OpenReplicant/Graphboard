defmodule Graphboard.Source.Folder.Slides do
  @moduledoc """
  The text of a PowerPoint file (.pptx), from the XML inside: of each slide, in the order they are shown, its title, the text of its
  shapes and tables, and the speaker's notes. Not taken: pictures, charts, diagrams (SmartArt), comments, and what stands on the layout
  behind the slides.
  """

  @slides 500
  # of XML in all
  @most 100_000_000

  @doc "`{:ok, text, first title or nil, left}` or `{:error, why}`. `part.(name)` is `{:ok, xml or nil}` or `{:error, why}`."
  def read(part) do
    with {:ok, shown} when shown not in [nil, ""] <- part.("ppt/presentation.xml"),
         {:ok, ids} <- parse(shown, [], &shown/2),
         {:ok, rels} <- part.("ppt/_rels/presentation.xml.rels"),
         {:ok, places} <- parse(rels, %{}, &rels/2) do
      names = for id <- Enum.reverse(ids), {_, target} <- [places[id]], name = member(target, "ppt/"), do: name
      {names, more} = Enum.split(names, @slides)

      names
      |> Enum.with_index(1)
      |> Enum.reduce_while({:ok, [], nil, 0}, fn {name, n}, {:ok, done, first, size} ->
        case slide(part, name) do
          {:ok, title, body, notes, read} ->
            if size + read > @most do
              {:halt, {:error, "there is more than #{div(@most, 1_000_000)} MB in it once unpacked"}}
            else
              head = if title, do: "## Slide #{n}: #{title}", else: "## Slide #{n}"

              block =
                Enum.join(
                  [head] ++ body ++ if(notes != [], do: ["Notes: " <> Enum.join(notes, "\n")], else: []),
                  "\n\n"
                )

              said? = title != nil or body != [] or notes != []
              {:cont, {:ok, [{block, said?} | done], first || title, size + read}}
            end

          error ->
            {:halt, error}
        end
      end)
      |> then(fn
        {:ok, done, first, _} ->
          if Enum.any?(done, &elem(&1, 1)) do
            left =
              if more != [], do: ["only the first #{@slides} of #{@slides + length(more)} slides are read"], else: []

            {:ok, done |> Enum.reverse() |> Enum.map_join("\n\n", &elem(&1, 0)), first, left}
          else
            {:error, "there is no text in it"}
          end

        error ->
          error
      end)
    else
      {:ok, _} -> {:error, "it is broken, or not a PowerPoint file"}
      error -> error
    end
  end

  # a name in the archive as a slide's is, and nothing that `unzip` would take for a pattern or an option
  defp member(target, from) do
    name =
      case target do
        "/" <> whole -> whole
        "../" <> up -> "ppt/" <> up
        here -> from <> here
      end

    if name =~ ~r{\Appt/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+\.xml\z}, do: name
  end

  defp slide(part, name) do
    rels = Path.dirname(name) <> "/_rels/" <> Path.basename(name) <> ".rels"

    with {:ok, xml} when xml != nil <- part.(name),
         {:ok, slide} <- parse(xml, begin(), &shape/2),
         {:ok, rels} <- part.(rels),
         {:ok, places} <- parse(rels, %{}, &rels/2),
         notes = Enum.find_value(places, fn {_, {kind, t}} -> kind =~ "/notesSlide" && member(t, "ppt/slides/") end),
         {:ok, notes_xml} <- if(notes, do: part.(notes), else: {:ok, nil}),
         {:ok, said} <- parse(notes_xml, begin(), &shape/2) do
      shapes = Enum.reverse(slide.shapes)
      {titles, others} = Enum.split_with(shapes, fn {type, _} -> type in ["title", "ctrTitle"] end)

      title =
        titles |> Enum.flat_map(&elem(&1, 1)) |> Enum.join(" ") |> String.replace(~r/\s+/u, " ") |> String.slice(0, 200)

      body = for {_, paras} <- others, paras != [], do: Enum.join(paras, "\n")
      # of the notes page only the notes, not the slide's number beside them
      notes = for {"body", paras} <- Enum.reverse(said.shapes), p <- paras, do: p

      {:ok, if(title != "", do: title), body, notes, byte_size(xml) + byte_size(notes_xml || "")}
    else
      {:ok, nil} -> {:error, "it is broken: a slide that it names is not there"}
      error -> error
    end
  end

  defp parse(nil, state, _), do: {:ok, state}

  defp parse(xml, state, fun) do
    options = [:skip_external_dtd, :disallow_entities, event_state: state, event_fun: fn e, _, s -> fun.(e, s) end]

    case :xmerl_sax_parser.stream(xml, options) do
      {:ok, state, _} -> {:ok, state}
      {_, _, why, _, _} -> {:error, "the XML in it is not as PowerPoint writes it: #{inspect(why)}"}
    end
  end

  # `r:id` of each slide, not its own `id`
  defp shown({:startElement, _, ~c"sldId", _, attrs}, s) do
    case Enum.find(attrs, fn {_, prefix, name, _} -> name == ~c"id" and prefix != [] end) do
      {_, _, _, id} -> [to_string(id) | s]
      nil -> s
    end
  end

  defp shown(_, s), do: s

  defp rels({:startElement, _, ~c"Relationship", _, attrs}, s),
    do: Map.put(s, attr(attrs, ~c"Id"), {attr(attrs, ~c"Type"), attr(attrs, ~c"Target")})

  defp rels(_, s), do: s

  # `shapes` are `{the kind of placeholder, [paragraph]}`, newest first
  defp begin, do: %{shapes: [], type: nil, paras: [], para: [], cells: nil, text?: false, skip: 0}

  defp shape({:startElement, _, name, _, _}, %{skip: n} = s) when n > 0 or name == ~c"Fallback",
    do: %{s | skip: n + 1}

  defp shape({:endElement, _, _, _}, %{skip: n} = s) when n > 0, do: %{s | skip: n - 1}

  defp shape({:startElement, _, name, _, attrs}, s) do
    case name do
      _ when name in [~c"sp", ~c"graphicFrame"] -> %{s | type: nil, paras: []}
      ~c"ph" -> %{s | type: attr(attrs, ~c"type") || "obj"}
      ~c"t" -> %{s | text?: true}
      ~c"br" -> %{s | para: [s.para, "\n"]}
      ~c"tbl" -> %{s | shapes: [{:table, []} | s.shapes]}
      ~c"tr" -> %{s | cells: []}
      ~c"p" -> %{s | para: []}
      _ -> s
    end
  end

  defp shape({:endElement, _, name, _}, s) do
    case name do
      ~c"t" ->
        %{s | text?: false}

      ~c"p" ->
        case s.para |> IO.chardata_to_string() |> String.trim() do
          "" -> %{s | para: []}
          text -> %{s | para: [], paras: [text | s.paras]}
        end

      # what a cell holds are the paragraphs since the one before
      ~c"tc" when s.cells != nil ->
        %{s | cells: [s.paras |> Enum.reverse() |> Enum.join(" ") | s.cells], paras: []}

      ~c"tr" ->
        row = s.cells |> List.wrap() |> Enum.reverse() |> Enum.reject(&(&1 == "")) |> Enum.join(" | ")
        [{:table, rows} | shapes] = s.shapes
        rows = if row == "", do: rows, else: rows ++ [row]
        %{s | cells: nil, shapes: [{:table, rows} | shapes]}

      _ when name in [~c"sp", ~c"graphicFrame"] ->
        %{s | type: nil, paras: [], shapes: [{s.type, Enum.reverse(s.paras)} | s.shapes]}

      _ ->
        s
    end
  end

  defp shape({kind, text}, %{text?: true, skip: 0} = s) when kind in [:characters, :ignorableWhitespace],
    do: %{s | para: [s.para, text]}

  defp shape(_, s), do: s

  defp attr(attrs, name), do: Enum.find_value(attrs, fn {_, _, n, value} -> n == name && to_string(value) end)
end

defmodule Graphboard.Source.Folder.Word do
  @moduledoc """
  The text of a Word file, from the XML inside: paragraphs, tables as rows of `a | b`, footnotes where they are referred to, and
  headings as in Markdown: what has the style of one or, where nothing has, a short line that is all bold. Not taken: what was
  deleted with changes tracked, comments, page headers and footers, and the numbers that Word itself gives to clauses and lists, which
  are not in the text.
  """

  # many a clause has the style of a heading, for its number: it is longer than this, or goes on, or begins as a part of a sentence
  @heading 100

  @doc "`{:ok, text}` or `{:error, why}`, from the parts of the file: `document`, and `styles` and `footnotes`, which may be nil."
  def text(document, styles, footnotes) do
    with {:ok, %{levels: levels}} <- parse(styles, %{levels: %{}, style: nil}, &style/2),
         {:ok, %{notes: notes}} <- parse(footnotes, begin(levels, %{}), &body/2),
         {:ok, %{out: [out]}} <- parse(document, begin(levels, notes), &body/2) do
      styled? = Enum.any?(out, &match?({n, _} when is_integer(n), &1))

      blocks =
        for block <- Enum.reverse(out) do
          case block do
            {:bold, text} when styled? -> text
            {:bold, text} -> {2, text}
            block -> block
          end
        end

      {:ok, blocks |> marked(true) |> Enum.join("\n\n")}
    end
  end

  # a heading with nothing under it is a line like any other, or it would be a passage that says nothing; not so the first, a title
  defp marked([{n, text} | rest], first?) do
    bare? = match?([], rest) or (match?([{m, _} | _] when m <= n, rest) and not first?)
    [if(bare?, do: text, else: String.duplicate("#", min(n, 6)) <> " " <> text) | marked(rest, false)]
  end

  defp marked([text | rest], _), do: [text | marked(rest, false)]
  defp marked([], _), do: []

  @doc "What the file says of itself (`docProps/core.xml`): its title, who made it, and when it was made and last changed."
  def says(nil), do: %{}

  def says(core) do
    case parse(core, %{at: nil}, &says/2) do
      {:ok, said} -> Map.delete(said, :at)
      _ -> %{}
    end
  end

  # external things are never fetched, and a file that declares entities, as Word never does, is refused
  defp parse(nil, state, _), do: {:ok, state}

  defp parse(xml, state, fun) do
    options = [:skip_external_dtd, :disallow_entities, event_state: state, event_fun: fn e, _, s -> fun.(e, s) end]

    case :xmerl_sax_parser.stream(xml, options) do
      {:ok, state, _} -> {:ok, state}
      {_, _, why, _, _} -> {:error, "the XML in it is not as Word writes it: #{inspect(why)}"}
    end
  end

  defp says({:startElement, _, name, _, _}, s), do: %{s | at: name}
  defp says({:endElement, _, _, _}, s), do: %{s | at: nil}

  defp says({:characters, text}, %{at: at} = s) when at in [~c"title", ~c"creator", ~c"created", ~c"modified"],
    do: Map.update(s, to_string(at), to_string(text), &(&1 <> to_string(text)))

  defp says(_, s), do: s

  # which styles are headings, and how deep: by name, by their place in the outline, or as the style they are based on
  defp style({:startElement, _, ~c"style", _, attrs}, s), do: %{s | style: attr(attrs, ~c"styleId")}
  defp style({:startElement, _, ~c"basedOn", _, attrs}, s), do: level(s, s.levels[attr(attrs, ~c"val")])
  defp style({:startElement, _, ~c"outlineLvl", _, attrs}, s), do: level(s, outline(attrs))

  defp style({:startElement, _, ~c"name", _, attrs}, s) do
    case attrs |> attr(~c"val") |> to_string() |> String.downcase() do
      "title" -> level(s, 1)
      "heading " <> n -> level(s, number(n))
      _ -> s
    end
  end

  defp style(_, s), do: s

  defp level(s, nil), do: s
  defp level(s, n), do: put_in(s.levels[s.style], n)

  # 9 is body text
  defp outline(attrs) do
    n = attrs |> attr(~c"val") |> to_string() |> number()
    if n && n < 9, do: n + 1
  end

  defp number(text), do: with({n, ""} <- Integer.parse(text), do: n, else: (_ -> nil))

  # `out` is a stack of what is being filled, each a list of blocks, newest first: the body, and in it the cells that are open.
  # `rows` are the open rows of tables, `paras` the open paragraphs (a text box is one inside another), `skip` what is passed over,
  # `bold?` whether what is said now is bold, nil outside a run
  defp begin(levels, notes),
    do: %{levels: levels, notes: notes, note: nil, out: [[]], rows: [], paras: [], skip: 0, text?: false, bold?: nil}

  # what was moved away with changes tracked, and the second form of a text box, for old programs
  defp body({:startElement, _, name, _, _}, %{skip: n} = s) when n > 0 or name in [~c"moveFrom", ~c"Fallback"],
    do: %{s | skip: n + 1}

  defp body({:endElement, _, _, _}, %{skip: n} = s) when n > 0, do: %{s | skip: n - 1}
  defp body({:startElement, _, name, {~c"w", _}, attrs}, s), do: open(name, attrs, s)
  defp body({:endElement, _, name, {~c"w", _}}, s), do: close(name, s)
  # a space that stands alone between two words is told as what may be ignored
  defp body({kind, text}, %{text?: true} = s) when kind in [:characters, :ignorableWhitespace], do: say(s, text)
  defp body(_, s), do: s

  defp open(~c"p", _, s), do: %{s | paras: [%{text: [], level: nil, bold?: true} | s.paras]}
  defp open(~c"r", _, s), do: %{s | bold?: false}
  defp open(~c"b", attrs, %{bold?: false} = s), do: %{s | bold?: attr(attrs, ~c"val") not in [~c"0", ~c"false"]}
  defp open(~c"t", _, s), do: %{s | text?: true}
  defp open(name, _, s) when name in [~c"tab", ~c"ptab"], do: say(s, "\t")
  defp open(name, _, s) when name in [~c"br", ~c"cr"], do: say(s, "\n")
  defp open(~c"noBreakHyphen", _, s), do: say(s, "-")
  defp open(~c"tr", _, s), do: %{s | rows: [[] | s.rows]}
  defp open(~c"tc", _, s), do: %{s | out: [[] | s.out]}
  defp open(~c"pStyle", attrs, s), do: heading(s, s.levels[attr(attrs, ~c"val")])
  defp open(~c"outlineLvl", attrs, s), do: heading(s, outline(attrs))
  defp open(~c"footnote", attrs, s), do: %{s | note: attr(attrs, ~c"id"), out: [[] | s.out]}

  defp open(~c"footnoteReference", attrs, s) do
    note = s.notes[attr(attrs, ~c"id")]
    if note in [nil, ""], do: s, else: say(s, " [#{note}] ")
  end

  defp open(_, _, s), do: s

  defp close(~c"t", s), do: %{s | text?: false}
  defp close(~c"r", s), do: %{s | bold?: nil}

  defp close(~c"p", %{paras: [p | paras], out: [block | out]} = s) do
    text = p.text |> Enum.reverse() |> IO.chardata_to_string() |> String.trim()

    kind = p.level || (p.bold? && :bold)

    cond do
      text == "" ->
        %{s | paras: paras}

      # in a cell a mark would only be in the way
      kind && out == [] && heading?(text) ->
        %{s | paras: paras, out: [[{kind, String.replace(text, ~r/\s+/, " ")} | block]]}

      true ->
        %{s | paras: paras, out: [[text | block] | out]}
    end
  end

  defp close(~c"tc", %{out: [cell | out], rows: [row | rows]} = s),
    do: %{s | out: out, rows: [[cell |> Enum.reverse() |> Enum.join("\n") | row] | rows]}

  defp close(~c"tr", %{rows: [row | rows], out: [block | out]} = s) do
    case row |> Enum.reverse() |> Enum.reject(&(&1 == "")) do
      [] -> %{s | rows: rows}
      cells -> %{s | rows: rows, out: [[Enum.join(cells, " | ") | block] | out]}
    end
  end

  defp close(~c"footnote", %{out: [note | out]} = s),
    do: %{s | out: out, note: nil, notes: Map.put(s.notes, s.note, note |> Enum.reverse() |> Enum.join(" "))}

  defp close(_, s), do: s

  defp say(%{paras: [p | paras]} = s, text) do
    bold? = p.bold? and (s.bold? == true or String.trim(to_string(text)) == "")
    %{s | paras: [%{p | text: [text | p.text], bold?: bold?} | paras]}
  end

  defp say(s, _), do: s

  defp heading(s, nil), do: s
  defp heading(%{paras: [p | paras]} = s, n), do: %{s | paras: [%{p | level: n} | paras]}
  defp heading(s, _), do: s

  defp heading?(text),
    do:
      String.length(text) <= @heading and text =~ ~r/\A[^\p{Ll}\n][^\n]*\z/u and not (text =~ ~r/([;:,.]|\b(and|or))\z/)

  defp attr(attrs, name), do: Enum.find_value(attrs, fn {_, _, n, value} -> n == name && value end)
end

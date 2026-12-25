defmodule Graphboard.Source.Folder.Sheet do
  @moduledoc """
  What is in the cells of a spreadsheet: a file of values with a mark between them (.csv, .tsv), an Excel file (.xlsx) or an
  OpenDocument one (.ods, `open_document/1`) from the XML inside.
  Each table is `{name, rows}`, and a row `{its number in the file, %{column => value}}`, columns from 0, without what is empty. Of a formula
  it is the result that was saved with it. A day is written as 2026-12-23, also where Excel has it as a number.
  """

  @doc "The rows of a text, or `{:error, why}`. `sep` is the mark between values; without one it is found."
  def values(text, sep \\ nil) do
    {sep, text, first} =
      case Regex.run(~r/\Asep=(.)\r?\n/i, text) do
        [line, said] -> {said, binary_part(text, byte_size(line), byte_size(text) - byte_size(line)), 2}
        nil -> {sep || separator(text), text, 1}
      end

    with {:ok, rows} <- lines(text, sep, first) do
      {:ok, for({n, values} <- rows, row = filled(values), row != %{}, do: {n, row})}
    end
  end

  defp filled(values) do
    for {v, i} <- Enum.with_index(values), v = String.trim(v), v != "", into: %{}, do: {i, v}
  end

  # the mark that is in the most lines equally often
  defp separator(text) do
    lines =
      text
      |> String.replace(~r/"[^"]*"/, "")
      |> String.split("\n", parts: 21)
      |> Enum.take(20)
      |> Enum.reject(&(String.trim(&1) == ""))

    Enum.max_by([",", ";", "\t", "|"], fn sep ->
      {count, times} =
        lines
        |> Enum.map(&(length(String.split(&1, sep)) - 1))
        |> Enum.reject(&(&1 == 0))
        |> Enum.frequencies()
        |> Enum.max_by(fn {count, times} -> {times, count} end, fn -> {0, 0} end)

      {times, count}
    end)
  end

  # RFC 4180: a value in quotes may hold the mark, a new line, and a quote written twice
  defp lines(text, sep, first), do: start(text, sep, %{at: first, row: first, values: [], rows: []})

  defp start("", _, %{values: []} = s), do: {:ok, Enum.reverse(s.rows)}
  defp start("\"" <> rest, sep, s), do: quoted(rest, sep, [], s)
  defp start(text, sep, s), do: plain(text, sep, [], s)

  defp plain("", _, value, s), do: {:ok, Enum.reverse(ended(value, s).rows)}
  defp plain("\r\n" <> rest, sep, value, s), do: start(rest, sep, ended(value, s))
  defp plain("\n" <> rest, sep, value, s), do: start(rest, sep, ended(value, s))

  defp plain(<<c::utf8, rest::binary>>, sep, value, s) do
    if <<c::utf8>> == sep,
      do: next(rest, sep, %{s | values: [value | s.values]}),
      else: plain(rest, sep, [value, <<c::utf8>>], s)
  end

  # after a mark there is always a value, if an empty one
  defp next("\"" <> rest, sep, s), do: quoted(rest, sep, [], s)
  defp next(text, sep, s), do: plain(text, sep, [], s)

  defp quoted("", _, _, s), do: {:error, "a quote that opens in line #{s.row} is never closed"}
  defp quoted("\"\"" <> rest, sep, value, s), do: quoted(rest, sep, [value, "\""], s)
  defp quoted("\"" <> rest, sep, value, s), do: plain(rest, sep, value, s)
  defp quoted("\n" <> rest, sep, value, s), do: quoted(rest, sep, [value, "\n"], %{s | at: s.at + 1})
  defp quoted(<<c::utf8, rest::binary>>, sep, value, s), do: quoted(rest, sep, [value, <<c::utf8>>], s)

  # a row has the number of the line where it begins
  defp ended(value, s) do
    values = [value | s.values] |> Enum.reverse() |> Enum.map(&IO.iodata_to_binary/1)
    %{s | rows: [{s.row, values} | s.rows], values: [], at: s.at + 1, row: s.at + 1}
  end

  @main ~c"http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  @strict ~c"http://purl.oclc.org/ooxml/spreadsheetml/main"

  @doc "The tables of an Excel file. `part` gives a part of it by name: `{:ok, xml}`, with nil for one that is not there, or `{:error, why}`."
  def excel(part) do
    with {:ok, book} when book not in [nil, ""] <- part.("xl/workbook.xml"),
         {:ok, %{sheets: sheets, from: from}} <- parse(book, %{sheets: [], from: ~D[1899-12-30]}, &book/2),
         {:ok, places} <- read(part, "xl/_rels/workbook.xml.rels", %{}, &places/2),
         {:ok, %{done: strings}} <- read(part, "xl/sharedStrings.xml", strings(), &strings/2),
         {:ok, %{days: days}} <- read(part, "xl/styles.xml", %{own: %{}, in?: false, days: []}, &styles/2) do
      known = %{
        from: from,
        strings: strings |> Enum.reverse() |> List.to_tuple(),
        days: days |> Enum.reverse() |> List.to_tuple()
      }

      sheets
      |> Enum.reverse()
      |> Enum.reduce_while({:ok, []}, fn {name, id}, {:ok, done} ->
        case places[id] && read(part, places[id], cells(known), &cells/2) do
          # a chart that is a sheet of its own has no cells
          nil -> {:cont, {:ok, done}}
          {:ok, %{rows: rows}} -> {:cont, {:ok, [{name, Enum.reverse(rows)} | done]}}
          error -> {:halt, error}
        end
      end)
      |> then(&with({:ok, done} <- &1, do: {:ok, Enum.reverse(done)}))
    else
      {:ok, _} -> {:error, "it is broken, or not an Excel file"}
      error -> error
    end
  end

  # what a file may repeat into being
  @cells 1_000_000
  @wide 16_384

  @doc """
  `{:ok, [{name, rows}]}` or `{:error, why}`, from `content.xml` of an .ods (OpenDocument 1.3, part 3). A cell or a row that is written once
  and repeated counts as often as it is there, to 1,000,000 cells in all.
  """
  def open_document(content) do
    state = %{
      tables: [],
      name: nil,
      rows: [],
      n: 0,
      row: %{},
      col: 0,
      times: 1,
      cell: nil,
      paras: [],
      text: nil,
      skip: 0,
      cells: 0
    }

    options = [:skip_external_dtd, :disallow_entities, event_state: state, event_fun: fn e, _, s -> ods(e, s) end]

    case :xmerl_sax_parser.stream(content, options) do
      {:ok, %{cells: n}, _} when n > @cells -> {:error, "there are more than #{@cells} cells in it"}
      {:ok, %{tables: tables}, _} -> {:ok, Enum.reverse(tables)}
      {_, _, why, _, _} -> {:error, "the XML in it is not as OpenDocument is written: #{inspect(why)}"}
    end
  end

  # comments, and a table inside a cell
  defp ods({:startElement, _, name, _, _}, %{skip: n} = s) when n > 0 or name == ~c"annotation", do: %{s | skip: n + 1}
  defp ods({:endElement, _, _, _}, %{skip: n} = s) when n > 0, do: %{s | skip: n - 1}

  defp ods({:startElement, _, name, {prefix, _}, attrs}, s) do
    case {prefix, name} do
      {~c"table", ~c"table"} -> %{s | name: to_string(attr(attrs, ~c"name") || ""), rows: [], n: 0}
      {~c"table", ~c"table-row"} -> %{s | row: %{}, col: 0, times: repeated(attrs, ~c"number-rows-repeated")}
      {~c"table", ~c"table-cell"} -> %{s | cell: attrs, paras: []}
      {~c"table", ~c"covered-table-cell"} -> %{s | cell: attrs, paras: []}
      {~c"text", ~c"p"} -> %{s | text: []}
      {~c"text", ~c"s"} -> ods_say(s, String.duplicate(" ", min(repeated(attrs, ~c"c"), 1_000)))
      {~c"text", ~c"tab"} -> ods_say(s, "\t")
      {~c"text", ~c"line-break"} -> ods_say(s, "\n")
      _ -> s
    end
  end

  defp ods({:endElement, _, name, {prefix, _}}, s) do
    case {prefix, name} do
      {~c"text", ~c"p"} when s.text != nil ->
        %{s | text: nil, paras: [IO.chardata_to_string(s.text) | s.paras]}

      {~c"table", cell} when cell in [~c"table-cell", ~c"covered-table-cell"] ->
        times = repeated(s.cell, ~c"number-columns-repeated")

        row =
          case ods_value(s.cell, s.paras) do
            v when v in [nil, ""] ->
              s.row

            v ->
              Enum.reduce(
                s.col..min(s.col + times, @wide)//1,
                s.row,
                &if(&1 < s.col + times, do: Map.put(&2, &1, v), else: &2)
              )
          end

        %{s | row: row, col: s.col + times, cell: nil}

      {~c"table", ~c"table-row"} ->
        cells = s.cells + map_size(s.row) * s.times

        rows =
          if s.row == %{} or cells > @cells,
            do: s.rows,
            else: Enum.reduce(1..s.times, s.rows, &[{s.n + &1, s.row} | &2])

        %{s | rows: rows, n: s.n + s.times, cells: cells, row: %{}}

      {~c"table", ~c"table"} ->
        %{s | tables: [{s.name, Enum.reverse(s.rows)} | s.tables], rows: []}

      _ ->
        s
    end
  end

  defp ods({kind, text}, %{text: t} = s) when t != nil and kind in [:characters, :ignorableWhitespace],
    do: ods_say(s, text)

  defp ods(_, s), do: s

  defp ods_say(%{text: nil} = s, _), do: s
  defp ods_say(s, more), do: %{s | text: [s.text, more]}

  defp repeated(attrs, name), do: max(number(attr(attrs, name)) || 1, 1)

  defp ods_value(attrs, paras) do
    said = fn name -> with v when v != nil <- attr(attrs, name), do: to_string(v) end

    case said.(~c"value-type") do
      type when type in ["float", "percentage", "currency"] ->
        case Float.parse(said.(~c"value") || "") do
          {x, ""} when x == trunc(x) and abs(x) < 1.0e15 -> trunc(x)
          {x, ""} -> x
          _ -> nil
        end

      "date" ->
        with d when d != nil <- said.(~c"date-value"),
             do: d |> String.replace_suffix("T00:00:00", "") |> String.replace("T", " ")

      "time" ->
        with t when t != nil <- said.(~c"time-value"),
             [_, h, m, sec] <- Regex.run(~r/\APT(\d+)H(\d+)M(\d+)/, t),
             do: Enum.map_join([h, m, sec], ":", &String.pad_leading(&1, 2, "0")),
             else: (_ -> nil)

      "boolean" ->
        said.(~c"boolean-value") == "true"

      _ ->
        (said.(~c"string-value") || paras |> Enum.reverse() |> Enum.join("\n")) |> String.trim()
    end
  end

  defp read(part, name, state, fun), do: with({:ok, xml} <- part.(name), do: parse(xml, state, fun))

  # as for Word: nothing outside is fetched, and a file that declares entities is refused
  defp parse(nil, state, _), do: {:ok, state}

  defp parse(xml, state, fun) do
    options = [:skip_external_dtd, :disallow_entities, event_state: state, event_fun: fn e, _, s -> fun.(e, s) end]

    case :xmerl_sax_parser.stream(xml, options) do
      {:ok, state, _} -> {:ok, state}
      {_, _, why, _, _} -> {:error, "the XML in it is not as Excel writes it: #{inspect(why)}"}
    end
  end

  defp book({:startElement, _, ~c"sheet", _, attrs}, s),
    do: %{s | sheets: [{to_string(attr(attrs, ~c"name")), attr(attrs, ~c"id")} | s.sheets]}

  # files from old Macs count the days from another one
  defp book({:startElement, _, ~c"workbookPr", _, attrs}, s),
    do: if(on?(attrs, ~c"date1904"), do: %{s | from: ~D[1904-01-01]}, else: s)

  defp book(_, s), do: s

  defp places({:startElement, _, ~c"Relationship", _, attrs}, s) do
    kind = attrs |> attr(~c"Type") |> to_string()
    target = attrs |> attr(~c"Target") |> to_string()

    if String.ends_with?(kind, "/worksheet"),
      do:
        Map.put(
          s,
          attr(attrs, ~c"Id"),
          if(target =~ ~r{\A/}, do: String.trim_leading(target, "/"), else: "xl/" <> target)
        ),
      else: s
  end

  defp places(_, s), do: s

  # texts are kept once, and cells have their numbers; how a word is pronounced in Japanese is not part of it
  defp strings, do: %{done: [], text: [], in?: false, skip?: false}

  defp strings({:startElement, _, ~c"si", _, _}, s), do: %{s | text: []}
  defp strings({:startElement, _, ~c"rPh", _, _}, s), do: %{s | skip?: true}
  defp strings({:endElement, _, ~c"rPh", _}, s), do: %{s | skip?: false}
  defp strings({:startElement, _, ~c"t", _, _}, s), do: %{s | in?: not s.skip?}
  defp strings({:endElement, _, ~c"t", _}, s), do: %{s | in?: false}
  defp strings({:endElement, _, ~c"si", _}, s), do: %{s | done: [IO.chardata_to_string(s.text) | s.done]}

  defp strings({kind, text}, %{in?: true} = s) when kind in [:characters, :ignorableWhitespace],
    do: %{s | text: [s.text, text]}

  defp strings(_, s), do: s

  # a cell's style says whether its number is shown as a day, as a time or as both: `days` has that for each style, nil for a number
  defp styles({:startElement, _, ~c"numFmt", _, attrs}, s),
    do: put_in(s.own[attr(attrs, ~c"numFmtId")], attrs |> attr(~c"formatCode") |> to_string() |> shown())

  defp styles({:startElement, _, ~c"cellXfs", _, _}, s), do: %{s | in?: true}
  defp styles({:endElement, _, ~c"cellXfs", _}, s), do: %{s | in?: false}

  defp styles({:startElement, _, ~c"xf", _, attrs}, %{in?: true} = s) do
    id = attr(attrs, ~c"numFmtId") || ~c"0"
    %{s | days: [Map.get_lazy(s.own, id, fn -> built_in(List.to_integer(id)) end) | s.days]}
  end

  defp styles(_, s), do: s

  defp built_in(n) when n in 14..17 or n in 27..31 or n in 36..36 or n in 50..58, do: :day
  defp built_in(22), do: :both
  defp built_in(n) when n in 18..21 or n in 32..35 or n in 45..47, do: :time
  defp built_in(_), do: nil

  # "dd/mm/yyyy hh:mm", but not the d of "red" in [Red] or of a word in quotes. An m alone may be a month or a minute
  defp shown(format) do
    marks = format |> String.replace(~r/"[^"]*"|\\.|_.|\*.|\[(?![hms]+\])[^\]]*\]/i, "") |> String.downcase()
    day? = marks =~ ~r/[dy]/ or marks =~ ~r/\A[^hs]*mmm/
    time? = marks =~ ~r/[hs]/ and not (marks =~ "general")

    cond do
      day? and time? -> :both
      day? -> :day
      time? -> :time
      true -> nil
    end
  end

  defp cells(known), do: %{known: known, rows: [], n: 0, row: %{}, i: -1, kind: nil, style: nil, text: [], in?: false}

  defp cells({:startElement, uri, name, _, attrs}, s) when uri in [@main, @strict] do
    case name do
      ~c"row" ->
        %{s | n: number(attr(attrs, ~c"r")) || s.n + 1, row: %{}, i: -1}

      ~c"c" ->
        %{
          s
          | i: column(attr(attrs, ~c"r")) || s.i + 1,
            kind: attr(attrs, ~c"t"),
            style: number(attr(attrs, ~c"s")) || 0,
            text: []
        }

      _ when name in [~c"v", ~c"t"] ->
        %{s | in?: true}

      _ ->
        s
    end
  end

  defp cells({:endElement, uri, name, _}, s) when uri in [@main, @strict] do
    case name do
      _ when name in [~c"v", ~c"t"] ->
        %{s | in?: false}

      ~c"c" ->
        case s.text |> IO.chardata_to_string() |> value(s) do
          v when v in [nil, ""] -> s
          v -> %{s | row: Map.put(s.row, s.i, v)}
        end

      ~c"row" ->
        if s.row == %{}, do: s, else: %{s | rows: [{s.n, s.row} | s.rows]}

      _ ->
        s
    end
  end

  defp cells({kind, text}, %{in?: true} = s) when kind in [:characters, :ignorableWhitespace],
    do: %{s | text: [s.text, text]}

  defp cells(_, s), do: s

  defp value("", _), do: nil

  defp value(text, %{kind: ~c"s", known: %{strings: strings}}) do
    case Integer.parse(text) do
      {n, ""} when n >= 0 and n < tuple_size(strings) -> strings |> elem(n) |> String.trim()
      _ -> nil
    end
  end

  defp value(text, %{kind: ~c"b"}), do: text == "1"
  defp value(text, %{kind: kind}) when kind in [~c"str", ~c"inlineStr", ~c"e"], do: String.trim(text)
  # a newer Excel may write a day as it is
  defp value(text, %{kind: ~c"d"}), do: String.replace_suffix(text, "T00:00:00", "")

  defp value(text, %{known: known, style: style}) do
    days = if style < tuple_size(known.days), do: elem(known.days, style)

    case Float.parse(text) do
      {x, ""} when days != nil and x >= 0 and x < 2_958_466 -> day(x, days, known.from)
      {x, ""} when x == trunc(x) and abs(x) < 1.0e15 -> trunc(x)
      {x, ""} -> x
      _ -> String.trim(text)
    end
  end

  defp day(x, shown, from) do
    seconds = round((x - trunc(x)) * 86_400)
    {days, seconds} = if seconds == 86_400, do: {trunc(x) + 1, 0}, else: {trunc(x), seconds}
    # Excel has a 29 February 1900, which there was not
    days = if from.year == 1899 and days < 60, do: days + 1, else: days
    time = seconds |> Time.from_seconds_after_midnight() |> Time.to_iso8601()

    cond do
      shown == :time and x < 1 -> time
      shown == :day or seconds == 0 -> from |> Date.add(days) |> Date.to_iso8601()
      true -> "#{from |> Date.add(days) |> Date.to_iso8601()} #{time}"
    end
  end

  defp column(nil), do: nil

  defp column(ref) do
    letters = Enum.take_while(ref, &(&1 in ?A..?Z))
    if letters != [], do: Enum.reduce(letters, 0, &(&2 * 26 + &1 - ?A + 1)) - 1
  end

  defp number(nil), do: nil
  defp number(text), do: with({n, ""} <- text |> to_string() |> Integer.parse(), do: n, else: (_ -> nil))
  defp on?(attrs, name), do: attr(attrs, name) in [~c"1", ~c"true"]
  defp attr(attrs, name), do: Enum.find_value(attrs, fn {_, _, n, value} -> n == name && value end)
end

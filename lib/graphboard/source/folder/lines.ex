defmodule Graphboard.Source.Folder.Lines do
  @moduledoc """
  The content lines that calendars (RFC 5545) and contacts (RFC 6350) are both written in: `NAME;PARAMETER=value:value`, with a long line folded
  over several. A line of more than 100 KB is passed over and counted; a picture or a key written into a file is one.
  """

  @most_line 100_000
  @most_lines 500_000
  # what is not words for a reader
  @pictures ~w(PHOTO LOGO SOUND KEY ATTACH)

  @doc """
  `{:ok, [{name, parameters, value}], left}` or `{:error, why}`. A name is in capitals and without its group; parameters are
  `%{capitals => value}`; a value is as written, with its escapes. `left` says what was passed over.
  """
  def read(bytes) do
    if String.contains?(bytes, <<0>>), do: {:error, "it is not text"}, else: split(bytes)
  end

  defp split(bytes) do
    lines =
      bytes
      |> String.replace_prefix("\uFEFF", "")
      |> :binary.replace("\r\n", "\n", [:global])
      |> :binary.replace("\r", "\n", [:global])
      |> :binary.replace(["\n ", "\n\t"], "", [:global])
      |> :binary.split("\n", [:global, :trim_all])

    {lines, more} = Enum.split(lines, @most_lines)

    {read, left} =
      Enum.reduce(lines, {[], %{}}, fn line, {read, left} ->
        case one(line) do
          {name, _, _} = found -> {[found | read], if(name in @pictures, do: count(left, :picture), else: left)}
          why -> {read, count(left, why)}
        end
      end)

    left =
      if(left[:long], do: ["#{left[:long]} lines of more than #{div(@most_line, 1000)} KB are not read"], else: []) ++
        if(left[:picture], do: ["pictures and attached files in it are not read"], else: []) ++
        if(left[:broken], do: ["#{left[:broken]} lines are not understood"], else: []) ++
        if(more != [], do: ["only its first #{@most_lines} lines are read"], else: [])

    {:ok, Enum.reverse(read), left}
  end

  defp count(left, why), do: Map.update(left, why, 1, &(&1 + 1))

  @line ~r/\A(?:[A-Za-z0-9-]+\.)?([A-Za-z0-9-]+)((?:;[^;:"]*(?:"[^"]*"[^;:"]*)*)*):(.*)\z/s

  defp one(line) when byte_size(line) > @most_line do
    case Regex.run(~r/\A(?:[A-Za-z0-9-]+\.)?([A-Za-z0-9-]+)[;:]/, binary_part(line, 0, 100)) do
      [_, name] -> if String.upcase(name) in @pictures, do: :picture, else: :long
      nil -> :long
    end
  end

  defp one(line) do
    case Regex.run(@line, text(line)) do
      [_, name, params, value] ->
        name = String.upcase(name)
        if name in @pictures, do: {name, %{}, ""}, else: {name, params(params), value}

      _ ->
        :broken
    end
  end

  # what is not UTF-8 is most often what Windows writes
  defp text(line) do
    if String.valid?(line),
      do: String.replace(line, ~r/[\x00-\x08\x0B-\x1F\x7F]/, ""),
      else: line |> :unicode.characters_to_binary(:latin1) |> text()
  end

  # `;TYPE=work;TYPE=voice` and `;TYPE=work,voice` say the same; vCard 2.1 writes `;WORK;VOICE`
  defp params(text) do
    ~r/;([^=;:"]*)(?:=((?:"[^"]*"|[^;:"])*))?/
    |> Regex.scan(text)
    |> Enum.reduce(%{}, fn
      [_, name, value], done ->
        # RFC 6868
        value =
          value
          |> String.replace("\"", "")
          |> String.replace(~r/\^([n'^])/, fn
            "^n" -> " "
            "^'" -> "\""
            "^^" -> "^"
          end)

        Map.update(done, String.upcase(name), value, &(&1 <> "," <> value))

      [_, bare], done ->
        Map.update(done, "TYPE", bare, &(&1 <> "," <> bare))
    end)
  end

  @doc "A text value without its escapes."
  def unescape(value) do
    String.replace(value, ~r/\\(.)/s, fn
      <<?\\, c>> when c in ~c"nN" -> "\n"
      <<?\\, rest::binary>> -> rest
    end)
  end

  @doc "The parts of a value that `;` or `,` divides, without their escapes."
  def parts(value, mark) do
    # a mark after a backslash is passed over, two backslashes are one
    "\\\\.(*SKIP)(*F)|#{mark}"
    |> Regex.compile!("s")
    |> Regex.split(value)
    |> Enum.map(&(&1 |> unescape() |> String.trim()))
  end
end

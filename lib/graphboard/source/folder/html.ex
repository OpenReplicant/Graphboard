defmodule Graphboard.Source.Folder.Html do
  @moduledoc """
  The words of a piece of HTML, such as a mail's: what stands between the tags, with a new line where a paragraph, a line, a row
  or a list item begins. Lost: links' addresses, pictures, and how it looks; what a style hides is read like the rest. It is not
  a browser: it goes through the text once, and nothing is fetched or run.
  """

  # their insides are not words for a reader
  @passed ~w(script style title template)
  @paragraph ~w(p div h1 h2 h3 h4 h5 h6 table ul ol blockquote hr pre section article header footer)
  @line ~w(br tr)

  # the names of the characters 160 to 255, in their order, and of the marks that are written most
  @latin ~w(nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro
            para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil
            Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave
            Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml
            igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute
            thorn yuml)
  @entities @latin
            |> Enum.with_index(160)
            |> Map.new(fn {name, n} -> {name, <<n::utf8>>} end)
            |> Map.merge(%{
              "amp" => "&",
              "lt" => "<",
              "gt" => ">",
              "quot" => "\"",
              "apos" => "'",
              "nbsp" => " ",
              "shy" => "",
              "zwnj" => "",
              "zwj" => "",
              "ndash" => "–",
              "mdash" => "—",
              "lsquo" => "‘",
              "rsquo" => "’",
              "ldquo" => "“",
              "rdquo" => "”",
              "bull" => "•",
              "hellip" => "…",
              "euro" => "€",
              "trade" => "™"
            })

  @doc "`html` is valid UTF-8."
  def text(html), do: html |> walk([]) |> Enum.reject(&(is_atom(&1) or is_tuple(&1))) |> plain()

  @links 200

  @doc """
  A saved page: `%{title:, heading:, text:, links:, more:}`: what its `<title>` and its first `<h1>` say, its words, and the addresses of the web
  that it links to, at most 200. `html` is valid UTF-8.
  """
  def page(html) do
    found = walk(html, [])
    {words, marks} = Enum.split_with(found, &(is_binary(&1) or is_list(&1)))

    heading =
      case Enum.split_while(found, &(&1 != :h1)) do
        {_, [:h1 | rest]} ->
          rest
          |> Enum.take_while(&(&1 != :end_h1))
          |> Enum.reject(&(is_atom(&1) or is_tuple(&1)))
          |> plain()
          |> one_line()

        _ ->
          nil
      end

    {links, more} =
      for({:href, to} <- marks, link = link(to), do: link) |> Enum.uniq() |> Enum.split(@links)

    title =
      with [_, title] <-
             Regex.run(
               ~r/<title(?:\s[^<>]{0,500})?>([^<]{1,1000})<\/title/i,
               binary_part(html, 0, min(byte_size(html), 200_000)) |> String.replace_invalid()
             ),
           do: title |> words() |> one_line(),
           else: (_ -> nil)

    %{title: title, heading: heading, text: plain(words), links: links, more: length(more)}
  end

  defp one_line(text),
    do: text |> String.replace(~r/\s+/u, " ") |> String.trim() |> then(&if(&1 != "", do: String.slice(&1, 0, 200)))

  # only an address of the web: the others are places in the page, files beside it, or programs
  defp link(to) do
    to = to |> words() |> String.trim()
    if byte_size(to) <= 2_000 and to =~ ~r{\Ahttps?://[^\s<>"]+\z}i, do: to
  end

  defp href(tag) do
    tag = binary_part(tag, 0, min(byte_size(tag), 4_000))

    case Regex.run(~r/[\s\/"']href\s*=\s*(?|"([^"]*)"|'([^']*)'|([^\s>"']+))/i, String.replace_invalid(tag)) do
      [_, to] -> {:href, to}
      _ -> :no_href
    end
  end

  defp plain(found) do
    found
    |> IO.iodata_to_binary()
    |> String.split("\n")
    |> Enum.map(&(&1 |> String.replace(~r/[ \t]+/, " ") |> String.trim() |> String.trim_trailing(" |")))
    |> rows([])
    |> Enum.join("\n")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  # a cell whose words are in a paragraph of their own leaves its mark on a line of its own: what is after it stands on its row all the
  # same. `done` is newest first
  defp rows([], done), do: Enum.reverse(done)

  defp rows(["|" | rest], done) do
    case {Enum.drop_while(done, &(&1 == "")), Enum.drop_while(rest, &(&1 == ""))} do
      {[before | done], [next | rest]} when next != "|" -> rows([before <> " | " <> next | rest], done)
      {done, rest} -> rows(rest, done)
    end
  end

  defp rows([line | rest], done), do: rows(rest, [line | done])

  defp walk(html, done) do
    case :binary.split(html, "<") do
      [rest] -> Enum.reverse([words(rest) | done])
      [before, after_] -> mark(after_, [words(before) | done])
    end
  end

  defp mark("!--" <> rest, done), do: walk(past(rest, "-->"), done)
  defp mark(<<c, _::binary>> = html, done) when c in ~c"!?", do: walk(past(html, ">"), done)

  defp mark(html, done) do
    case Regex.run(~r{\A(/?)([A-Za-z][A-Za-z0-9:-]*)}, html) do
      [all, close, name] ->
        rest = tag_end(binary_part(html, byte_size(all), byte_size(html) - byte_size(all)))
        name = String.downcase(name)

        cond do
          name == "h1" and close == "" ->
            walk(rest, [:h1, "\n\n" | done])

          name == "h1" ->
            walk(rest, ["\n\n", :end_h1 | done])

          close == "" and name == "a" ->
            walk(rest, [
              href(binary_part(html, byte_size(all), byte_size(html) - byte_size(all) - byte_size(rest))) | done
            ])

          close == "" and name in @passed ->
            walk(passed(rest, name), done)

          close == "" and name == "li" ->
            walk(rest, ["\n- " | done])

          name in @paragraph ->
            walk(rest, ["\n\n" | done])

          name in @line ->
            walk(rest, ["\n" | done])

          close == "/" and name in ["td", "th"] ->
            walk(rest, [" | " | done])

          true ->
            walk(rest, done)
        end

      # a < that begins no tag is a < of the text
      nil ->
        walk(html, ["<" | done])
    end
  end

  # what comes after the > that ends a tag; one in a value in quotes does not. A quote elsewhere is a mark like another, as in title=Joe's
  defp tag_end(""), do: ""
  defp tag_end(">" <> rest), do: rest

  defp tag_end("=" <> rest) do
    case String.trim_leading(rest) do
      <<q, value::binary>> when q in ~c"\"'" -> value |> past(<<q>>) |> tag_end()
      value -> tag_end(value)
    end
  end

  defp tag_end(<<_, rest::binary>>), do: tag_end(rest)

  defp past(text, mark) do
    case :binary.split(text, mark) do
      [_, rest] -> rest
      [_] -> ""
    end
  end

  defp passed(html, name) do
    case Regex.run(Regex.compile!("</#{name}(?=[\\s/>])", "i"), html, return: :index) do
      [{at, length}] -> tag_end(binary_part(html, at + length, byte_size(html) - at - length))
      nil -> ""
    end
  end

  # in HTML a new line in the text is a space like another
  defp words(""), do: ""

  defp words(text) do
    text = String.replace(text, ~r/\s+/u, " ")

    Regex.replace(~r/&(#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[A-Za-z][A-Za-z0-9]{1,8});/, text, fn all, name ->
      case name do
        "#x" <> hex -> character(String.to_integer(hex, 16), all)
        "#X" <> hex -> character(String.to_integer(hex, 16), all)
        "#" <> digits -> character(String.to_integer(digits), all)
        _ -> Map.get(@entities, name, all)
      end
    end)
  end

  defp character(n, _) when n in [0xA0], do: " "
  defp character(n, _) when n in [9, 10, 13] or n in 32..0xD7FF or n in 0xE000..0x10FFFF, do: <<n::utf8>>
  defp character(_, all), do: all
end

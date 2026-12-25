defmodule Graphboard.Source.Folder.Notes do
  @moduledoc """
  What a Markdown note says beside its words: the front matter above it, and its links to other files.

  **Front matter** is between a first line `---` and the next `---` or `...`, within the first 64 KB. It is YAML, of which only a small
  part is read, with no library: `key: value`, a list as `[a, b]` or as lines of `- item`, quotes around a value. What is nested, written
  over several lines (`|`, `>`), or uses anchors, aliases or tags of YAML (`&`, `*`, `!`, `{`) is not read, and said so.

  **Links** are `[[name]]` (also `[[name|words]]`, `[[name#heading]]`) and `[words](other.md)`; those in code are passed over, as are
  addresses of the web. At most 500 of a note.
  """

  @head 65_536
  @keys 30
  @values 50
  @links 500

  @doc "`{title, creator, date}` as says, `tags`, the other `fields`, the note without the front matter, and what was not read."
  def front(text) do
    head = binary_part(text, 0, min(byte_size(text), @head))
    head = if String.valid?(head), do: head, else: String.replace_invalid(head)

    case Regex.run(~r/\A---[ \t]*\n(?:(.*?)\n)??(?:---|\.\.\.)[ \t]*(?:\n|\z)/s, head) do
      [all | inner] ->
        {pairs, unread?} = pairs(List.first(inner, ""))
        {tags, fields} = Enum.split_with(pairs, fn {k, _} -> String.downcase(k) in ["tags", "tag"] end)

        tags =
          for({_, v} <- tags, one <- if(is_list(v), do: v, else: String.split(v, ",")), do: tag(one))
          |> Enum.reject(&(&1 == ""))
          |> Enum.uniq()

        found = fn key ->
          Enum.find_value(fields, fn {k, v} -> (String.downcase(k) == key and is_binary(v)) && v end)
        end

        left =
          if(unread?,
            do: ["some of its front matter is not read: what is nested or written in YAML's other ways"],
            else: []
          ) ++
            if(length(fields) > @keys, do: ["only the first #{@keys} fields of its front matter are kept"], else: []) ++
            if(length(tags) > @values, do: ["only its first #{@values} tags are kept"], else: [])

        %{
          says: %{"title" => found.("title"), "creator" => found.("author"), "created" => found.("date")},
          tags: Enum.take(tags, @values),
          fields: fields |> Enum.take(@keys) |> Map.new(),
          body: binary_part(text, byte_size(all), byte_size(text) - byte_size(all)),
          left: left
        }

      nil ->
        %{says: %{}, tags: [], fields: %{}, body: text, left: []}
    end
  end

  defp tag(text), do: text |> String.trim() |> String.trim_leading("#") |> String.slice(0, 100)

  # `{[{key, value or [value]}], something was not read?}`
  defp pairs(head) do
    {pairs, open, unread?} =
      head
      |> String.split("\n")
      |> Enum.reduce({[], nil, false}, fn line, {pairs, open, unread?} ->
        cond do
          line =~ ~r/\A\s*(#.*)?\z/ ->
            {pairs, open, unread?}

          open != nil and match?([_, _], Regex.run(~r/\A\s*- +(.*)\z/, line)) ->
            [_, item] = Regex.run(~r/\A\s*- +(.*)\z/, line)

            case scalar(item) do
              {:ok, v} -> {pairs, {elem(open, 0), [v | elem(open, 1)]}, unread?}
              :no -> {pairs, open, true}
            end

          true ->
            pairs = closed(pairs, open)

            case Regex.run(~r/\A([\p{L}\p{N}_][\p{L}\p{N}_ .-]{0,59}):(?:[ \t]+(.*))?\z/u, line) do
              [_, key] ->
                {pairs, {key, []}, unread?}

              [_, key, value] ->
                case value(String.trim(value)) do
                  :empty -> {pairs, {key, []}, unread?}
                  {:ok, v} -> {[{key, v} | pairs], nil, unread?}
                  :no -> {pairs, nil, true}
                end

              nil ->
                {pairs, nil, true}
            end
        end
      end)

    {pairs |> closed(open) |> Enum.reverse(), unread?}
  end

  # a key with nothing after it and no list below it says nothing, or begins what is nested
  defp closed(pairs, nil), do: pairs
  defp closed(pairs, {_, []}), do: pairs
  defp closed(pairs, {key, items}), do: [{key, items |> Enum.reverse() |> Enum.take(@values)} | pairs]

  defp value(""), do: :empty
  defp value("#" <> _), do: :empty

  defp value("[" <> rest) do
    case Regex.run(~r/\A((?:"[^"]*"|'[^']*'|[^\[\]{}"'])*)\]\s*(#.*)?\z/, rest) do
      [_, inner | _] ->
        items = for [item] <- Regex.scan(~r/(?:"[^"]*"|'[^']*'|[^,"'])+/, inner), {:ok, v} <- [scalar(item)], do: v
        {:ok, Enum.take(items, @values + 1)}

      nil ->
        :no
    end
  end

  defp value(text), do: scalar(text)

  defp scalar(text) do
    case String.trim(text) do
      "\"" <> rest -> quoted(rest, "\"")
      "'" <> rest -> quoted(rest, "'")
      <<c, _::binary>> when c in ~c"|>&*!{}[]%@`" -> :no
      "" -> :no
      plain -> {:ok, plain |> String.replace(~r/\s+#.*\z/, "") |> String.slice(0, 200)}
    end
  end

  defp quoted(rest, q) do
    case String.split(rest, q, parts: 2) do
      [inner, after_] ->
        if after_ =~ ~r/\A\s*(#.*)?\z/, do: {:ok, String.slice(inner, 0, 200)}, else: :no

      _ ->
        :no
    end
  end

  @wiki ~r/\[\[([^\[\]\n|#]{1,200})(?:#[^\[\]\n|]{0,200})?(?:\|[^\[\]\n]{0,200})?\]\]/u
  @inline ~r/\[[^\[\]\n]{0,500}\]\(\s{0,10}(<[^<>\n]{1,500}>|[^()\s<>]{1,500})(?:\s{1,10}"[^"\n]{0,200}")?\s{0,10}\)/u

  @doc "`{[{:wiki, name} | {:path, path}], left}` of the text of a note."
  def links(body) do
    prose = prose(body)

    links =
      Enum.uniq(
        for([_, name] <- Regex.scan(@wiki, prose), name = String.trim(name), name != "", do: {:wiki, name}) ++
          for([_, to] <- Regex.scan(@inline, prose), path = path(to), do: {:path, path})
      )

    {links, more} = Enum.split(links, @links)
    {links, if(more != [], do: ["only its first #{@links} links are followed"], else: [])}
  end

  # without what is in code
  defp prose(text) do
    {kept, _} =
      text
      |> String.split("\n")
      |> Enum.reduce({[], nil}, fn line, {kept, fence} ->
        mark = with([_, m] <- Regex.run(~r/\A {0,3}(```|~~~)/, line), do: m, else: (_ -> nil))

        cond do
          fence == nil and mark -> {kept, mark}
          fence == nil -> {[String.replace(line, ~r/`[^`]*`/, " ") | kept], nil}
          mark == fence -> {kept, nil}
          true -> {kept, fence}
        end
      end)

    kept |> Enum.reverse() |> Enum.join("\n")
  end

  # a link to a file: no scheme, and not only a place in the same note
  defp path(to) do
    to = to |> String.trim_leading("<") |> String.trim_trailing(">") |> String.split(["#", "?"]) |> hd()

    if to != "" and not (to =~ ~r/\A[a-z][a-z0-9+.-]+:/i) and not String.starts_with?(to, "//") do
      decoded = Regex.replace(~r/%([0-9A-Fa-f]{2})/, to, fn _, h -> <<String.to_integer(h, 16)>> end)
      if String.valid?(decoded), do: decoded, else: to
    end
  end

  @doc "The keys that the links of the note `from` are to, of the files with the keys in `index` (`index/1`)."
  def resolve(links, from, {keys, names}) do
    [root | _] = String.split(from, "/")
    here = from |> String.split("/") |> Enum.drop(-1)

    links
    |> Enum.map(fn
      {:wiki, name} ->
        wanted = String.downcase(name)

        found =
          for k <- Map.get(names, wanted |> String.split("/") |> List.last(), []),
              String.contains?(wanted, "/") == false or
                String.ends_with?(String.downcase(k), "/" <> wanted) or
                String.ends_with?(String.downcase(Path.rootname(k)), "/" <> wanted),
              do: k

        # the one beside the note, and else the only one
        case Enum.filter(found, &(String.split(&1, "/") |> Enum.drop(-1) == here)) do
          [one] -> one
          _ -> if length(found) == 1, do: hd(found)
        end

      {:path, path} ->
        start = if String.starts_with?(path, "/"), do: [root], else: here

        to =
          path
          |> String.split("/", trim: true)
          |> Enum.reduce_while(start, fn
            ".", at -> {:cont, at}
            "..", [_, _ | _] = at -> {:cont, Enum.drop(at, -1)}
            # out of the folder
            "..", _ -> {:halt, nil}
            part, at -> {:cont, at ++ [part]}
          end)

        if to do
          key = Enum.join(to, "/")
          Enum.find([key, key <> ".md"], &MapSet.member?(keys, &1))
        end
    end)
    |> Enum.reject(&(&1 in [nil, from]))
    |> Enum.uniq()
  end

  @doc "What `resolve/3` looks in: the keys, and them by their file's name in small letters, with and without its ending."
  def index(keys) do
    names =
      for key <- keys, name = key |> String.split("/") |> List.last() |> String.downcase() do
        [{name, key} | if(Path.extname(name) in [".md", ".markdown"], do: [{Path.rootname(name), key}], else: [])]
      end
      |> List.flatten()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    {MapSet.new(keys), names}
  end
end

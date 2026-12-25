defmodule Graphboard.Source.Decisions do
  @moduledoc "Decisions kept as rows of a Markdown table, `| S-340 | 2026-12-22 | **What was decided.** Why ... |`. Everything taken is stated by the text's form."
  @behaviour Graphboard.Source

  @impl true
  def about, do: "Decisions kept as rows of a Markdown table."

  @impl true
  def args, do: "FILE PROJECT FILE_URL"

  @impl true
  def board, do: "projects"

  @impl true
  def read([file, project, uri]), do: file |> File.read!() |> read(project, uri)

  @doc "What `Graphboard.Graph.add/3` takes, from the file's text. `project` is the key of the project that keeps the file."
  def read(text, project, uri) do
    rows = for [_, key, rest] <- Regex.scan(~r/^\| *([A-Z]+-\d+) *\|(.*)\|\s*$/m, text), do: row(key, rest)
    known = MapSet.new(rows, & &1.key)

    %{
      "origin" => "decisions",
      "nodes" =>
        for(
          r <- rows,
          do: %{
            "type" => "Decision",
            "key" => r.key,
            "name" => r.key,
            "props" => %{"title" => r.title} |> put("date", r.date)
          }
        ),
      "edges" =>
        for(
          r <- rows,
          do: %{"source" => ["Decision", r.key], "relation" => "part_of", "target" => ["Project", project]}
        ) ++
          for(
            r <- rows,
            {relation, key} <- links(r),
            key in known,
            key != r.key,
            do: %{"source" => ["Decision", r.key], "relation" => relation, "target" => ["Decision", key]}
          ),
      "documents" =>
        for(
          r <- rows,
          do: %{
            "uri" => "#{uri}##{r.key}",
            "title" => "#{r.key}: #{r.title}",
            "text" => r.text,
            "about" => ["Decision", r.key],
            "said_at" => r.date
          }
        )
    }
  end

  defp row(key, rest) do
    date = with [d] <- Regex.run(~r/\b20\d\d-\d\d-\d\d\b/, rest), do: d
    text = rest |> String.replace(~r/^\s*20\d\d-\d\d-\d\d\s*\|/, "") |> String.trim()

    title =
      case Regex.run(~r/\*\*(.+?)\*\*/s, text),
        do: (
          [_, t] -> t
          nil -> text |> String.split(~r/(?<=[.!?])\s/) |> hd()
        )

    %{key: key, date: date, text: text, title: title |> String.replace("`", "") |> String.slice(0, 300)}
  end

  # "Supersedes S-312 where ...", "replaces S-224 d's"; any other mention refers to it
  defp links(%{text: text}) do
    replaced =
      for [_, keys] <- Regex.scan(~r/\b(?:supersed\w+|replac\w+)\s+((?:[A-Z]+-\d+(?:,\s*|\s+and\s+)?)+)/i, text),
          [key] <- Regex.scan(~r/[A-Z]+-\d+/, keys),
          do: key

    said = for [key] <- Regex.scan(~r/\b[A-Z]+-\d+\b/, text), key not in replaced, do: key
    Enum.uniq(Enum.map(replaced, &{"supersedes", &1}) ++ Enum.map(said, &{"refers_to", &1}))
  end

  defp put(map, _, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)
end

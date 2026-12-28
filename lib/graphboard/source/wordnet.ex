defmodule Graphboard.Source.WordNet do
  @moduledoc """
  The meanings of words, from Open English WordNet's release in JSON (a .zip): `FILE [SUBJECT...]`. No model.

  A meaning (a synset) is a `LexicalConcept`: its name is its first word, its `labels` the other words for it and their irregular forms (`loaves`), its `definition` what WordNet says it is.
  Its key is its number in the Collaborative Interlingual Index, `ili:i77699`, which stays from one edition to the next and is the same in the wordnets of
  other languages; the few that have none have `oewn:` and the edition's own number. Links go by these:

  | WordNet | here |
  |---|---|
  | hypernym, instance_hypernym | `broader` |
  | similar, also, attribute | `related` |
  | mero_part, mero_member, mero_substance | `part_of`, from the part to the whole; `how` says which of the three |

  With a subject, as WordNet's files are named (`food`, `noun.food`, `verb.consumption`), only those meanings are read, and what they are kinds of, up to
  the top. A link to a meaning that was not read is left out, and so are the other relations; both are counted. What is read later adds to it, and
  nothing is taken back.

  Open English WordNet is under CC BY 4.0: say so where its words are passed on.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Input

  @broader ~w(hypernym instance_hypernym)
  @related ~w(similar also attribute)
  @part ~w(mero_part mero_member mero_substance)
  @links @broader ++ @related ++ @part
  # of a synset, what is no link
  @own ~w(members definition example ili partOfSpeech wikidata source)
  # the most that the file may be, and what is in it
  @zipped 50_000_000
  @whole 300_000_000

  @impl true
  def about,
    do:
      "What words can mean and how the meanings hang together, from Open English WordNet (CC BY 4.0). Give it a board of its own."

  @impl true
  def args, do: "FILE [SUBJECT...]"

  @impl true
  def board, do: "words"

  @impl true
  def read([file | subjects]) do
    all = file |> Input.bytes!(@zipped) |> synsets(file)
    kept = kept(all, subjects)

    {links, left} =
      Enum.reduce(kept, {[], []}, fn {id, s}, {links, left} ->
        for {relation, targets} <- s,
            is_binary(relation),
            relation not in @own,
            is_list(targets),
            t <- targets,
            reduce: {links, left} do
          {links, left} ->
            cond do
              relation not in @links -> {links, [relation | left]}
              not is_map_key(kept, t) -> {links, ["#{relation} to one that was not read" | left]}
              true -> {[link(relation, key(id, s), key(t, kept[t])) | links], left}
            end
        end
      end)

    %{
      "origin" => "wordnet",
      "nodes" => for({id, s} <- kept, do: thing(id, s)),
      # two meanings that are each like the other are linked once
      "edges" => Enum.uniq_by(links, &{Enum.sort([&1["source"], &1["target"]]), &1["relation"]}),
      "say" => Input.say([{"links left out", left}])
    }
  end

  defp thing(id, s) do
    [name | labels] = s["members"]

    %{
      "type" => "LexicalConcept",
      "key" => key(id, s),
      "name" => Input.text(name, 300),
      "props" =>
        Input.props(%{
          "labels" => Enum.uniq(labels ++ s[:forms]) -- [name],
          "definition" => s["definition"] |> List.wrap() |> Enum.join("; ") |> Input.text(),
          "subject" => s[:subject],
          "wikidata" => s["wikidata"] |> List.wrap() |> Enum.join(" ")
        })
    }
  end

  defp key(_, %{"ili" => "i" <> _ = ili}), do: "ili:" <> ili
  defp key(id, _), do: "oewn:" <> id

  defp link(relation, a, b) when relation in @broader, do: edge(a, "broader", b, %{})
  defp link(relation, a, b) when relation in @related, do: edge(a, "related", b, %{})
  # the whole says what its parts are
  defp link("mero_" <> how, a, b), do: edge(b, "part_of", a, %{"how" => how})

  defp edge(a, relation, b, props),
    do: %{
      "source" => ["LexicalConcept", a],
      "relation" => relation,
      "target" => ["LexicalConcept", b],
      "props" => props
    }

  defp kept(all, []), do: all

  defp kept(all, subjects) do
    there = all |> Enum.map(fn {_, s} -> s[:subject] end) |> Enum.uniq()

    chosen =
      for asked <- subjects do
        case Enum.filter(there, &(&1 == asked or String.ends_with?(&1, "." <> asked))) do
          [] -> raise "there is no subject #{asked}; there are #{there |> Enum.sort() |> Enum.join(", ")}"
          found -> found
        end
      end
      |> List.flatten()

    up(for({id, s} <- all, s[:subject] in chosen, do: id), all, %{})
  end

  # with all that they are kinds of
  defp up([], _, kept), do: kept

  defp up(ids, all, kept) do
    new = for id <- ids, not is_map_key(kept, id), s = all[id], into: %{}, do: {id, s}
    up(for({_, s} <- new, r <- @broader, t <- List.wrap(s[r]), uniq: true, do: t), all, Map.merge(kept, new))
  end

  defp synsets(bytes, file) do
    files =
      case :zip.table(bytes) do
        {:ok, [_ | entries]} ->
          for {:zip_file, name, info, _, _, _} <- entries, subject(name) || letter?(name), do: {name, elem(info, 1)}

        {:error, _} ->
          raise "#{file} is not a zip file"
      end

    if not Enum.any?(files, &subject(elem(&1, 0))), do: raise("#{file} has no synsets of Open English WordNet in JSON")

    if files |> Enum.map(&elem(&1, 1)) |> Enum.sum() > @whole,
      do: raise("#{file} holds more than #{div(@whole, 1_000_000)} MB")

    {:ok, read} = :zip.unzip(bytes, [:memory, file_list: Enum.map(files, &elem(&1, 0))])

    {words, meanings} = Enum.split_with(read, fn {name, _} -> letter?(name) end)

    forms =
      for {_, text} <- words,
          {word, by_part} <- JSON.decode!(text),
          {part, %{"form" => forms}} <- by_part,
          into: %{},
          do: {{word, part}, List.wrap(forms)}

    for {name, text} <- meanings, {id, %{"members" => [_ | _] = members} = s} <- JSON.decode!(text), into: %{} do
      # an adjective that belongs to another (`s`) is among the words an adjective
      part = if s["partOfSpeech"] == "s", do: "a", else: s["partOfSpeech"]
      {id, Map.merge(s, %{subject: subject(name), forms: Enum.flat_map(members, &Map.get(forms, {&1, part}, []))})}
    end
  end

  # the words by letter: entries-a.json
  defp letter?(name), do: Path.basename(to_string(name)) =~ ~r/^entries-\w\.json$/

  # src/yaml/noun.food.json; the frames of verbs are no synsets
  defp subject(name) do
    case Regex.run(~r/^(?:noun|verb|adj|adv)\.\w+(?=\.json$)/, Path.basename(to_string(name))) do
      [subject] -> subject
      nil -> nil
    end
  end
end

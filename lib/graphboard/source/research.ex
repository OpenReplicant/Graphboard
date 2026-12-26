defmodule Graphboard.Source.Research do
  @moduledoc """
  A research graph: which papers were found for which question, what they claim, which goals that would serve, and what came of trying it. From a
  `hopper.json` of version 1, which `morphogen research day` writes; whatever writes that form can be read.

  An `Article` has arXiv's number as its key, so that several systems that read one paper share it. A `Claim`, `Goal`, `Trial` and `Question` belong to
  the system that says them, so their keys begin with its name, `NAME#`. Papers and models wrote the words: all of it is text, and an address is
  kept only when it is https.
  """
  @behaviour Graphboard.Source
  alias Graphboard.Source.Input

  @most 20_000

  @impl true
  def board, do: "research"

  @impl true
  def about,
    do:
      "Papers, what they claim, the goals that serves, and what came of trying it: the list that Morphogen's research writes."

  @impl true
  def args, do: "hopper.json [NAME]"

  @impl true
  def read([file | name]), do: file |> Input.file!() |> model(List.first(name), file)

  @doc "What `Graphboard.Graph.add/3` takes, from the file's text; the system is called `name`, or else what the file calls it."
  def model(text, name \\ nil, path \\ "the file") do
    said =
      with(
        {:ok, %{"version" => 1} = said} <- JSON.decode(text),
        do: said,
        else: (_ -> raise("#{path} is not a hopper.json of version 1"))
      )

    name = Input.name(path, name || words(map(said["system"])["name"], 200) || Path.rootname(Path.basename(path)))
    at = &"#{name}##{&1}:#{&2}"

    if Enum.sum_by(~w(papers claims tests), &length(all(said, &1))) > @most,
      do: raise("#{path} has more than #{@most} entries")

    questions =
      for t <- all(said, "topics"), key = words(t["name"], 200) do
        thing("Question", at.("question", key), words(t["question"], 1_000) || key, %{})
      end

    goals =
      for g <- all(said, "goals"), key = words(g["name"], 200) do
        thing("Goal", at.("goal", key), key, %{
          "Says" => words(g["says"]),
          "Weight" => number(g["weight"]),
          "Why" => words(g["because"])
        })
      end

    articles =
      for p <- all(said, "papers"), id = words(p["id"], 60), title = words(p["title"], 500), into: %{} do
        props = %{
          "url" => address(p["url"]),
          "Published" => words(p["published"], 40),
          "Read" => if(p["status"] == "read", do: "yes", else: "no")
        }

        {id, thing("Article", "arXiv:" <> id, title, props)}
      end

    trials =
      for t <- all(said, "tests"), key = words(t["name"], 200), into: %{} do
        r = map(t["result"])

        props = %{
          "Change" => words(t["change"]),
          "Part" => words(t["part"], 200),
          "State" => words(t["state"], 60),
          "Chance" => number(t["chance"]),
          "Hours" => number(t["hours"]),
          "Gain" => number(r["gain"]),
          "Gain from" => number(r["from"]),
          "Gain to" => number(r["to"]),
          "Measured" => words(r["measure"], 500),
          "url" => address(t["url"])
        }

        {key, thing("Trial", at.("trial", key), words(t["change"], 120) || key, props)}
      end

    claims =
      for c <- all(said, "claims"),
          key = words(c["name"], 200),
          says = words(c["statement"]),
          article = articles[c["paper"]] do
        props = %{
          "State" => words(c["state"], 60),
          "Chance" => number(c["chance"]),
          "Worth" => number(c["worth"]),
          "About" => words(c["about"], 200),
          "Needs" => words(c["needs"], 400)
        }

        %{thing: thing("Claim", at.("claim", key), says, props), says: c, article: article}
      end

    known = MapSet.new(questions ++ goals, & &1["key"])

    found =
      for p <- all(said, "papers"),
          a = articles[p["id"]],
          q <- strings(p["topics"]),
          do: {a, "about", "Question", at.("question", q)}

    links =
      for({a, relation, type, key} <- found, key in known, do: link([a["type"], a["key"]], relation, [type, key])) ++
        Enum.flat_map(claims, fn %{thing: %{"key" => key}, says: c, article: a} ->
          me = ["Claim", key]

          [link(me, "stated_in", ["Article", a["key"]])] ++
            for(
              s <- all(c, "serves"),
              goal = at.("goal", words(s["goal"], 200) || ""),
              goal in known,
              do:
                me
                |> link("serves", ["Goal", goal])
                |> Map.put("props", Input.props(%{"by" => words(s["by"], 20), "why" => words(s["because"], 500)}))
            ) ++
            for(t <- strings(c["tests"]), trial = trials[t], do: link(me, "tried_by", ["Trial", trial["key"]]))
        end)

    %{
      "origin" => "research",
      "under" => name <> "#",
      "nodes" => questions ++ goals ++ Map.values(articles) ++ Map.values(trials) ++ Enum.map(claims, & &1.thing),
      "edges" => Enum.uniq(links),
      "documents" => Enum.map(claims, &document/1)
    }
  end

  # a claim in words, so that it is found by what it means
  defp document(%{thing: thing, says: c, article: article}) do
    lines = [
      words(c["statement"]),
      if(c["quote_checked"] == true and words(c["quote"]), do: "In the paper's words: \"#{words(c["quote"], 500)}\""),
      if(words(c["state"]), do: "Here: #{words(c["state"], 60)}."),
      words(c["reason"]),
      if(words(c["needs"]), do: "To try it here it would need: #{words(c["needs"], 400)}")
    ]

    %{
      "uri" => thing["key"],
      "title" => article["name"],
      "text" => lines |> Enum.filter(& &1) |> Enum.join("\n\n"),
      "about" => ["Claim", thing["key"]]
    }
  end

  defp thing(type, key, name, props),
    do: %{"type" => type, "key" => key, "name" => Input.text(name, 500), "props" => Input.props(props)}

  defp link(from, relation, to), do: %{"source" => from, "relation" => relation, "target" => to}

  defp all(map, key), do: for(%{} = x <- List.wrap(map[key]), do: x)
  defp strings(l), do: for(x <- List.wrap(l), is_binary(x), do: x)
  defp map(m), do: if(is_map(m), do: m, else: %{})
  defp number(n), do: if(is_number(n), do: n)
  defp address(url), do: if(is_binary(url) and url =~ ~r{\Ahttps://[^\s"'<>]+\z}, do: Input.text(url, 500))

  defp words(s, most \\ 2_000) do
    with s when s != "" <- s |> Input.text(most) |> String.trim(), do: s, else: (_ -> nil)
  end
end

defmodule Graphboard.Step.Wikipedia do
  @moduledoc """
  Looks up in Wikipedia what somebody on a board does not know. Who asks adds the `Concept`, and an open `Question` that is `about` it, in one call:

      %{"nodes" => [%{"type" => "Concept", "key" => "riddim", "name" => "riddim"},
                    %{"type" => "Question", "key" => "what is riddim", "name" => "What is riddim?",
                      "props" => %{"property" => "definition", "state" => "open", "meant" => "a style of dubstep"}}],
        "edges" => [%{"source" => ["Question", "what is riddim"], "relation" => "about", "target" => ["Concept", "riddim"]}]}

  What it finds hangs on that concept: its definition, the passages of the article, what it is a kind or a part of, where there are pictures and sounds of it. No model reads the article; with an embedder
  the right one is chosen better (`Graphboard.Step.Wikipedia.Article`).

  **An encyclopedia is one source among others.** The definition is a statement by this step (`Graphboard.Belief`), with the version of the article as its evidence, so it has a trust of its own, and
  other sources may say otherwise. All else is `provisional`.

  **What is sent out** is the concept's name, or its number at Wikidata when it has one, and nothing else: not what is `meant`, nor who asks. It works on the boards where it may write. The name of a `Person` whom it may read of is never sent. A name with a
  capital letter is only sent from a board that is for the public (`names` in `set/1`), since on another it may be somebody's.

  When it cannot be said which of several is meant, the question stays open and has them as `could_be`; it is looked up again when `meant` is changed.
  """
  @behaviour Graphboard.Step
  alias Graphboard.{Belief, DB, Graph, Names}
  alias Graphboard.Step.Wikipedia.Article

  # a name, and not a sentence
  @longest 80
  @long 60_000

  @doc """
  `:language` turns it on: `"en"` is en.wikipedia.org. `:names` (`"public"`): the words of the boards from which names with a capital letter may be sent (`visibility`), with commas between, or `*` for all. `:chars` (8,000): the
  most that is kept of one article. `:pause` (400): the ms between two requests over time, 150 a minute; Wikimedia
  allows [200](https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits) to one who says who asks. `:wikipedia` and `:wikidata`: other addresses, for tests.
  """
  def set(opts) do
    opts = opts || []
    given = fn k -> if opts[k] not in [nil, ""], do: opts[k] end

    settings =
      if language = given.(:language) do
        language =~ ~r/\A[a-z]{2,3}(-[a-z-]+)?\z/ ||
          raise ArgumentError, "GRAPHBOARD_WIKIPEDIA is the language of a Wikipedia, such as en"

        %{
          language: language,
          names: (given.(:names) || "public") |> String.split(",", trim: true) |> Enum.map(&String.trim/1),
          chars: given.(:chars) || 8_000,
          pause: given.(:pause) || 400,
          free: free(),
          wikipedia: given.(:wikipedia) || "https://#{language}.wikipedia.org",
          wikidata: given.(:wikidata) || "https://www.wikidata.org"
        }
      end

    Application.put_env(:graphboard, :wikipedia, settings)
  end

  # when the next request is due, for all who ask
  defp free do
    free = :atomics.new(1, [])
    :atomics.put(free, 1, System.monotonic_time(:millisecond))
    free
  end

  @doc "The settings, or `nil` when nothing is looked up."
  def settings, do: Application.get_env(:graphboard, :wikipedia)

  @impl true
  def wants, do: %{"what" => ["node"], "op" => ["added", "changed"], "type" => ["Question"]}

  @impl true
  def run(changes, step) do
    changes
    |> Enum.map(& &1["id"])
    |> Enum.uniq()
    |> Enum.reduce_while(:ok, fn id, :ok ->
      case look_up(id, step) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp look_up(question, step) do
    settings = settings()

    with {:ok, %{} = asked} <- DB.as(step["principal"], fn -> asked(question, step) end) do
      case unsaid(asked, settings) || article(asked, settings) do
        {:ok, found, article} -> keep(asked, found, article, step)
        {:none, could_be} -> close(asked, step, %{"title" => title(could_be), "could_be" => could_be})
        {:error, why} -> {:error, why}
        why -> close(asked, step, %{"title" => why})
      end
    else
      {:ok, nil} -> :ok
      {:error, why} -> {:error, why}
    end
  end

  defp title([]), do: "Wikipedia has no article of that name"
  defp title(could_be), do: "say in `meant` which: #{Enum.join(could_be, "; ")}"

  defp article(asked, settings) do
    found =
      if asked["item"],
        do: Article.of_item(asked["item"], settings),
        else: Article.find(asked["name"], asked["meant"], settings)

    with {:ok, found} <- found, {:ok, article} <- Article.read(found, settings), do: {:ok, found, article}
  end

  # The question as it is now, if it is still to be looked up. It may have been, when the same change comes twice
  defp asked(question, step) do
    if DB.one("select $1::text::uuid in (select graphboard.may(2)) as may", [step["board"]])["may"] do
      DB.one(
        """
        select q.id, q.key, q.name as question, q.props->>'meant' as meant, n.id as node, n.type, n.key as thing, n.name, n.props->>'wikidata' as item, b.visibility
          from graphboard.node q join graphboard.edge e on e.source = q.id and e.relation = 'about' and e.status <> 'retired' join graphboard.node n on n.id = e.target
          join graphboard.term t on t.name = n.type join graphboard.board b on b.id = q.board
         where q.id = $1::text::uuid and q.board = $2::text::uuid and n.board = q.board and q.type = 'Question' and 'Concept' in (t.name, t.parent)
           -- one of belief's own is settled by what sources say
           and q.origin <> 'belief' and q.props->>'property' = 'definition' and q.props->>'state' = 'open'
           and (q.props->>'looked_up' is null or q.props->>'meant' is distinct from q.props->>'looked_up_for')
         order by e.id limit 1
        """,
        [question, step["board"]]
      )
      |> somebody()
    else
      {:error, :forbidden}
    end
  end

  # whether it is the name of somebody whom this step may read of, or a part of it, or has it
  defp somebody(nil), do: nil

  defp somebody(asked) do
    name = plain(asked["name"])
    like = String.replace(name, ~r/[\\%_]/, "\\\\\\0")

    %{"yes" => yes} =
      DB.one(
        """
        select exists (select from graphboard.label l join graphboard.node p on p.id = l.node join graphboard.term t on t.name = p.type
                        where 'Person' in (t.name, t.parent) and l.kind <> 'key' and (l.text = any($1) or l.text like $2 or l.text like $3)) as yes
        """,
        [[name | Names.runs(name)], like <> " %", "% " <> like]
      )

    Map.put(asked, "somebody", yes)
  end

  # why this name is not sent out, or `nil`
  defp unsaid(asked, settings) do
    name = asked["name"]

    cond do
      asked["somebody"] ->
        "not looked up: it is the name of somebody"

      String.length(name) > @longest or name =~ ~r/[@|#<>\[\]{}\n]/ ->
        "not looked up: it is no name of a subject"

      name =~ ~r/\p{Lu}/u and settings.names != ["*"] and asked["visibility"] not in settings.names ->
        "not looked up: with a capital letter it may be somebody's name, and this board is #{asked["visibility"]}"

      true ->
        nil
    end
  end

  ## Into the graph

  defp close(asked, step, props) do
    with {:ok, _} <- DB.as(step["principal"], fn -> answered(asked, step, props) end), do: :ok
  end

  defp answered(asked, step, props) do
    props = Map.merge(props, %{"looked_up" => Date.to_iso8601(Date.utc_today()), "looked_up_for" => asked["meant"]})

    Graph.put(step["board"], %{
      "origin" => step["name"],
      "nodes" => [
        %{
          "type" => "Question",
          "key" => asked["key"],
          "name" => asked["question"],
          "props" => props,
          "status" => "provisional"
        }
      ]
    })
  end

  # the subject has an article, or is only spoken of in one
  defp keep(asked, found, article, step) do
    written =
      DB.as(
        step["principal"],
        fn ->
          if found.section, do: spoken_of(asked, found, article, step), else: itself(asked, found, article, step)
        end,
        @long
      )

    with {:ok, _} <- written do
      Graphboard.Expectation.Runner.observed()
      :ok
    end
  end

  defp itself(asked, found, article, step) do
    board = step["board"]
    me = asked["node"]

    # not as `labels`, by which texts are read: riddim is also called swamp
    here = %{
      "wikidata" => found.item,
      "article" => article.url,
      "called" => article.called,
      "pictures" => article.pictures,
      "sounds" => article.sounds
    }

    here = Map.reject(here, fn {_, v} -> v in [nil, []] end)

    # what is there already under this number is the same idea with another word
    same = for %{"id" => id} <- with_items(board, [found.item]), id != me, do: edge(me, "exact_match", id, %{})
    {nodes, ends} = others(article.links, me, board)

    edges =
      for %{link: {relation, way, how}} = l <- article.links, other = ends[l.item], other != me do
        props = if how, do: %{"how" => how}, else: %{}
        if way == :on, do: edge(me, relation, other, props), else: edge(other, relation, me, props)
      end

    Graph.put(board, %{
      "origin" => step["name"],
      "nodes" => [%{concept(asked["thing"], asked["name"], here) | "type" => asked["type"]} | nodes],
      "edges" => same ++ edges,
      "documents" => document(asked, article, board)
    })

    said = %{
      "thing" => me,
      "property" => "definition",
      "value" => article.first,
      "evidence" => article.version,
      "sure" => found.sure,
      "at" => article.at
    }

    case Belief.stated(board, [said]) do
      {:error, why} ->
        {:error, why}

      _ ->
        answered(asked, step, %{
          "state" => "answered",
          "settled_as" => String.slice(article.first, 0, 200),
          "title" => article.title,
          "could_be" => found.others
        })
    end
  end

  # no article of its own: what is said of it, and the idea that it belongs to
  defp spoken_of(asked, found, article, step) do
    board = step["board"]
    {nodes, ends} = others([%{item: found.item, name: found.title, about: nil}], asked["node"], board)

    Graph.put(board, %{
      "origin" => step["name"],
      "nodes" => nodes,
      "edges" => for({_, other} <- ends, other != asked["node"], do: edge(asked["node"], "related", other, %{})),
      "documents" => document(asked, article, board)
    })

    answered(asked, step, %{"title" => "no article of its own: #{found.title} speaks of it, under #{found.section}"})
  end

  # an article that another concept has already stays there
  defp document(asked, article, board) do
    had =
      DB.one("select about from graphboard.document where board = $1::text::uuid and uri = $2 and about is not null", [
        board,
        article.url
      ])

    if had == nil or had["about"] == asked["node"],
      do: [
        %{
          "uri" => article.url,
          "title" => "#{article.title}, Wikipedia",
          "text" => article.text,
          "about" => asked["node"],
          "said_at" => article.at
        }
      ],
      else: []
  end

  # The ideas that `me` is linked to: those that the board has, by number or by name, and new ones for the rest. `{to add, item => id or [type, key]}`
  defp others(links, me, board) do
    links = links |> Enum.reject(&is_nil(&1.item)) |> Enum.uniq_by(& &1.item)
    had = for %{"id" => id, "item" => item} <- with_items(board, Enum.map(links, & &1.item)), into: %{}, do: {item, id}

    links
    |> Enum.reject(&is_map_key(had, &1.item))
    |> Enum.reduce({[], had}, fn l, {nodes, ends} ->
      props = Map.reject(%{"wikidata" => l.item, "description" => l.about}, fn {_, v} -> v == nil end)
      key = plain(l.name)

      case called(board, l.name) do
        # a word on this board that nobody has looked up
        [%{"id" => id, "key" => key, "name" => name, "item" => nil}] when id != me ->
          {[concept(key, name, props) | nodes], Map.put(ends, l.item, id)}

        had ->
          # another idea has that name, there or among these
          key = if had == [] and not Enum.any?(nodes, &(&1["key"] == key)), do: key, else: "#{key} (#{l.item})"
          {[concept(key, l.name, props) | nodes], Map.put(ends, l.item, ["Concept", key])}
      end
    end)
  end

  defp with_items(board, items) do
    DB.all(
      "select id, props->>'wikidata' as item from graphboard.node where board = $1::text::uuid and type = 'Concept' and props->>'wikidata' = any($2) and status <> 'retired' order by created_at",
      [board, Enum.reject(items, &is_nil/1)]
    )
  end

  defp called(board, name) do
    DB.all(
      "select id, key, name, props->>'wikidata' as item from graphboard.node where board = $1::text::uuid and type = 'Concept' and (key = $2 or lower(name) = $2)",
      [board, plain(name)]
    )
  end

  # as `graphboard.label` has it
  defp plain(name), do: name |> String.trim() |> String.downcase()

  defp concept(key, name, props),
    do: %{"type" => "Concept", "key" => key, "name" => name, "props" => props, "status" => "provisional"}

  defp edge(a, relation, b, props),
    do: %{"source" => a, "relation" => relation, "target" => b, "props" => props, "status" => "provisional"}
end

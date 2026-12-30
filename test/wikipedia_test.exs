defmodule Graphboard.WikipediaTest do
  # not beside the others: it sets where things are looked up, for all
  use Graphboard.Case, async: false
  alias Graphboard.{Belief, Step}
  alias Graphboard.Step.Wikipedia
  alias Graphboard.Step.Wikipedia.Article

  ## A small encyclopedia

  @pages %{
    "Riddim" => {"Q1", "rhythm of Jamaican music", "A riddim is the backing track of a reggae song."},
    "Riddim (genre)" =>
      {"Q2", "genre of electronic dance music",
       "Riddim is a style of dubstep. It began in the U.K. in 2012.\n\n\n== History ==\n\n\n=== Start ===\nIt came from London.\n\n\n== Sound ==\nIt has triplets at 140 beats per minute.\n\n\n=== Bass ===\nThe bass repeats.\n\n\n== References ==\nNone."},
    "Dubstep" =>
      {"Q3", "genre of electronic dance music",
       "Dubstep is dance music.\n\n\n== Sound ==\nIt is slow.\n\n\n=== Wobble bass ===\nA bass that moves with an oscillator.\n\n\n=== The drop ===\nThen it stops."},
    "Satay" => {"Q4", "dish of grilled meat", "Satay is a dish from Java, with peanut sauce."}
  }
  @lists %{"Drop" => ["Dubstep"], "Riddim (disambiguation)" => ["Riddim", "Riddim (genre)"]}
  @redirects %{"wobble bass" => {"Dubstep", "Wobble_bass"}, "sate" => {"Satay", nil}}
  @found %{"riddim" => ["Riddim", "Riddim (genre)", "Dubstep"], "satay" => ["Satay"], "drop" => ["Drop", "Satay"]}
  @names %{"Q188451" => "music genre", "Q20474" => "Dubstep", "Q99" => "peanut", "Q746549" => "dish"}
  @claims %{
    "Q2" => %{"P31" => ["Q188451"], "P279" => ["Q20474"], "P18" => ["Riddim night.jpg"]},
    "Q4" => %{"P31" => ["Q746549"], "P527" => ["Q99"]}
  }

  defp page(title) do
    title = String.capitalize(title, :ascii) |> then(&if(@pages[title] || @lists[title], do: title, else: &1))

    case {@pages[title], @lists[title]} do
      {{item, about, text}, _} ->
        more =
          %{
            "extract" => text,
            "revisions" => [%{"revid" => 77, "timestamp" => "2026-11-02T10:00:00Z"}],
            "description" => about,
            "pageprops" => %{"wikibase_item" => item}
          }

        Map.put(more, "title", title)

      {_, [_ | _]} ->
        %{"title" => title, "pageprops" => %{"disambiguation" => ""}}

      _ ->
        %{"title" => title, "missing" => true}
    end
  end

  defp said(%{"generator" => "search"} = q) do
    pages = for {t, n} <- Enum.with_index(@found[q["gsrsearch"]] || [], 1), do: Map.put(page(t), "index", n)
    %{"query" => %{"pages" => Enum.reverse(pages)}}
  end

  # one at a time, to see that the rest is asked for
  defp said(%{"generator" => "links"} = q) do
    all = @lists[String.capitalize(q["titles"])] || []
    n = String.to_integer(q["gplcontinue"] || "0")
    answer = %{"query" => %{"pages" => for(t <- Enum.slice(all, n, 1), do: page(t))}}

    if n + 1 < length(all),
      do: Map.put(answer, "continue", %{"gplcontinue" => "#{n + 1}", "continue" => "||"}),
      else: answer
  end

  defp said(%{"action" => "query"} = q) do
    case @redirects[q["titles"]] do
      {to, nil} -> %{"query" => %{"redirects" => [%{"to" => to}], "pages" => [page(to)]}}
      {to, part} -> %{"query" => %{"redirects" => [%{"to" => to, "tofragment" => part}], "pages" => [page(to)]}}
      nil -> %{"query" => %{"pages" => for(t <- String.split(q["titles"], "|"), do: page(t))}}
    end
  end

  defp said(%{"action" => "wbgetentities", "props" => "sitelinks"} = q) do
    title = Enum.find_value(@pages, fn {t, {item, _, _}} -> if item == q["ids"], do: t end)
    %{"entities" => %{q["ids"] => %{"sitelinks" => if(title, do: %{"enwiki" => %{"title" => title}}, else: %{})}}}
  end

  defp said(%{"action" => "wbgetentities", "props" => "labels" <> _} = q) do
    entities =
      for id <- String.split(q["ids"], "|"),
          into: %{},
          do: {id, %{"labels" => %{"en" => %{"value" => @names[id]}}, "descriptions" => %{}}}

    %{"entities" => entities}
  end

  defp said(%{"action" => "wbgetentities"} = q) do
    claims =
      for {p, values} <- @claims[q["ids"]] || %{}, into: %{} do
        {p,
         for v <- values do
           value = if p == "P18", do: v, else: %{"id" => v}
           %{"rank" => "normal", "mainsnak" => %{"datavalue" => %{"value" => value}}}
         end}
      end

    aliases = if q["ids"] == "Q2", do: %{"en" => [%{"value" => "swamp"}]}, else: []
    %{"entities" => %{q["ids"] => %{"claims" => claims, "aliases" => aliases}}}
  end

  # the settings that ask it; the test is told all that is asked
  defp wiki(more \\ []) do
    test = self()

    url =
      serve(fn asked, headers ->
        send(test, {:asked, asked, headers})
        if more[:down], do: {429, %{}}, else: {200, said(asked)}
      end)

    Wikipedia.set([language: "en", wikipedia: url, wikidata: url] ++ Keyword.delete(more, :down))
    on_exit(fn -> Wikipedia.set(nil) end)
    Wikipedia.settings()
  end

  defp asked do
    receive do
      {:asked, asked, headers} -> [{asked, headers} | asked()]
    after
      0 -> []
    end
  end

  ## Finding and reading

  test "what is meant chooses the article, and is not sent out" do
    settings = wiki()

    assert {:ok, %{title: "Riddim (genre)", item: "Q2"}} =
             Article.find("riddim", "a loud style of dubstep", settings)

    assert {:ok, %{title: "Riddim", item: "Q1"}} = Article.find("riddim", "Jamaican rhythm", settings)
    all = asked()
    assert length(all) > 6
    refute inspect(Enum.map(all, &elem(&1, 0))) =~ ~r/loud|style|Jamaican/
    assert Enum.all?(all, fn {_, h} -> h["user-agent"] =~ "https://github.com/OpenReplicant/Graphboard" end)
  end

  test "with nothing said, it is the one of that name; of a name that may be several, none" do
    settings = wiki()
    assert {:ok, %{title: "Riddim", sure: 0.5, others: ["Riddim (genre)"]}} = Article.find("riddim", nil, settings)
    assert {:ok, %{title: "Satay", sure: 0.9, others: []}} = Article.find("sate", nil, settings)
    assert {:none, _} = Article.find("drop", nil, settings)
    assert {:none, []} = Article.find("qwzx", nil, settings)
    assert {:none, []} = Article.find("qwzx", "a word for nothing", settings)
  end

  test "after the first few, the requests of all who ask go out one after another" do
    settings = wiki(pause: 20)
    look = fn _ -> Article.find("sate", nil, settings) end

    {ms, _} =
      :timer.tc(fn -> 1..20 |> Enum.map(&Task.async(fn -> look.(&1) end)) |> Task.await_many() end, :millisecond)

    many = length(asked())
    assert many >= 40
    assert ms >= (many - 20) * 20 - 20
  end

  test "the text has headings, no references, and what tells how it came about only when there is room" do
    {_, _, text} = @pages["Riddim (genre)"]
    whole = Article.text(text, nil, 8_000)
    assert whole =~ "### Start\nIt came from London."
    # a heading with nothing under it but others
    refute whole =~ "History"
    assert whole =~ "## Sound\nIt has triplets at 140 beats per minute.\n\n\n### Bass\nThe bass repeats."
    refute whole =~ "References"
    short = Article.text(text, nil, 160)
    assert short =~ "## Sound"
    refute short =~ "London"
    assert Article.text(String.duplicate("word ", 1_000), nil, 100) |> String.length() <= 100
  end

  test "a redirect to a section gives that section, and says nothing of what the article is about" do
    settings = wiki()
    {:ok, found} = Article.find("wobble bass", nil, settings)
    assert found.section == "Wobble bass"
    assert {:ok, article} = Article.read(found, settings)
    assert article.text == "## Wobble bass\nA bass that moves with an oscillator."
    assert article.url =~ "/wiki/Dubstep#Wobble_bass"
    assert article.links == []
  end

  test "the first sentence does not end at a short form" do
    settings = wiki()
    {:ok, article} = Article.read(%{title: "Riddim (genre)", item: "Q2", section: nil}, settings)
    assert article.first == "Riddim is a style of dubstep."
    assert article.version =~ "oldid=77"
    assert article.called == ["swamp"]
    assert article.pictures == ["https://commons.wikimedia.org/wiki/Special:FilePath/Riddim_night.jpg"]
  end

  ## The step

  defp name(c), do: "wikipedia#{c.n}"

  defp step(c, level \\ "write") do
    {:ok, _} = Step.add(c.owner, %{"name" => name(c), "runs" => "wikipedia"})
    on_exit(fn -> Step.remove(c.owner, name(c)) end)
    if level, do: {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", name(c), level)
    Step.Runner.look()
  end

  defp ask(c, subject, props \\ %{}) do
    {:ok, _} =
      Graph.add(c.ann["id"], c.board, %{
        "nodes" => [
          %{"type" => "Concept", "key" => String.downcase(subject), "name" => subject},
          %{
            "type" => "Question",
            "key" => "what is #{subject}",
            "name" => "What is #{subject}?",
            "props" => Map.merge(%{"property" => "definition", "state" => "open"}, props)
          }
        ],
        "edges" => [
          %{
            "source" => ["Question", "what is #{subject}"],
            "relation" => "about",
            "target" => ["Concept", String.downcase(subject)]
          }
        ]
      })
  end

  defp see(c, sql, params \\ []) do
    {:ok, rows} = DB.as(c.ann["id"], fn -> DB.all(sql, [c.board | params]) end)
    rows
  end

  defp node(c, key),
    do: see(c, "select * from graphboard.node where board = $1::text::uuid and key = $2", [key]) |> List.first()

  defp looked_up(c, subject) do
    wait_for(fn ->
      Step.Runner.look()
      q = node(c, "what is #{subject}")
      q["props"]["looked_up"] && q
    end)
  end

  defp links(c) do
    see(c, """
    select a.name as a, e.relation as r, b.name as b, e.status from graphboard.edge e join graphboard.node a on a.id = e.source join graphboard.node b on b.id = e.target
     where e.board = $1::text::uuid and e.relation not in ('about', 'mentions') order by 1, 2, 3
    """)
  end

  test "without the setting there is no such step, and a wrong language is said at the start" do
    assert Wikipedia.settings() == nil
    refute is_map_key(Step.built_in(), "wikipedia")
    assert_raise ArgumentError, ~r/such as en/, fn -> Wikipedia.set(language: "en.evil.example/") end
  end

  test "a question becomes a definition with its source, a text, and links to other ideas", c do
    wiki()
    step(c)

    {:ok, _} =
      Graph.add(c.ann["id"], c.board, %{"nodes" => [%{"type" => "Concept", "key" => "dubstep", "name" => "Dubstep"}]})

    ask(c, "riddim", %{"meant" => "a style of dubstep"})
    q = looked_up(c, "riddim")
    assert q["props"]["state"] == "answered"
    assert q["props"]["title"] == "Riddim (genre)"

    riddim = node(c, "riddim")
    assert %{"wikidata" => "Q2", "called" => ["swamp"], "pictures" => [_]} = riddim["props"]
    # what was there stays confirmed
    assert riddim["status"] == "confirmed"

    assert [%{"value" => "Riddim is a style of dubstep.", "evidence" => evidence, "by" => by}] =
             see(
               c,
               "select s.value, s.evidence, p.name as by from graphboard.statement s join graphboard.principal p on p.id = s.said_by where s.board = $1::text::uuid"
             )

    assert evidence =~ "oldid=77"
    assert by == name(c)
    {:ok, believed} = Belief.of(c.ann["id"], c.board, riddim["id"], "definition")
    assert inspect(believed) =~ "a style of dubstep"

    assert Enum.map(links(c), &{&1["a"], &1["r"], &1["b"], &1["status"]}) ==
             [{"riddim", "broader", "Dubstep", "provisional"}, {"riddim", "is_a", "music genre", "provisional"}]

    # the word that was there is that idea now, and not a second one
    assert %{"name" => "Dubstep", "props" => %{"wikidata" => "Q20474"}} = node(c, "dubstep")

    assert [%{"title" => "Riddim (genre), Wikipedia", "about" => about}] =
             see(c, "select title, about from graphboard.document where board = $1::text::uuid")

    assert about == riddim["id"]
  end

  test "the same again changes nothing and asks nothing", c do
    wiki()
    step(c)
    ask(c, "satay")
    looked_up(c, "satay")

    assert [{"peanut", "part_of", "satay"}, {"satay", "is_a", "dish"}] =
             Enum.map(links(c), &{&1["a"], &1["r"], &1["b"]})

    asked()
    {:ok, :ok} = Step.again(c.owner, name(c))
    ask(c, "sate")
    looked_up(c, "sate")
    # only for the new one, which is the same idea with another word
    assert Enum.all?(asked(), fn {a, _} -> "satay" not in Map.values(a) end)
    assert {"sate", "exact_match", "satay"} in Enum.map(links(c), &{&1["a"], &1["r"], &1["b"]})
    assert [%{"n" => 1}] = see(c, "select count(*)::int as n from graphboard.document where board = $1::text::uuid")
  end

  test "one that may be several stays open, and is looked up again when it is said which", c do
    wiki()
    step(c)
    ask(c, "drop")
    assert %{"state" => "open", "title" => "Wikipedia has no article" <> _} = looked_up(c, "drop")["props"]
    ask(c, "drop", %{"meant" => "dance music"})
    Step.Runner.look()

    q =
      wait_for(fn ->
        q = node(c, "what is drop")
        q["props"]["state"] == "answered" && q
      end)

    assert q["props"]["title"] == "Dubstep"
  end

  test "somebody's name is not sent, nor a capital letter from a board that is private", c do
    wiki()
    {:ok, people} = Access.board(c.ann["id"], "people#{c.n}")

    {:ok, _} =
      Graph.add(c.ann["id"], people, %{"nodes" => [%{"type" => "Person", "key" => "rose", "name" => "Rose Tanner"}]})

    step(c)
    {:ok, :ok} = Access.grant(c.ann["id"], "people#{c.n}", name(c), "read")
    for s <- ["rose", "tanner", "rose tanner's shop", "Joe", "joe@heat.example", "a|b"], do: ask(c, s)

    for s <- ["rose", "tanner", "rose tanner's shop"],
        do: assert(looked_up(c, s)["props"]["title"] =~ "the name of somebody")

    assert looked_up(c, "Joe")["props"]["title"] =~ "this board is private"
    for s <- ["joe@heat.example", "a|b"], do: assert(looked_up(c, s)["props"]["title"] =~ "no name of a subject")
    assert asked() == []
  end

  test "it needs write, and one that is refused by Wikipedia is tried again later", c do
    wiki(down: true)
    step(c, "read")
    ask(c, "satay")
    row = fn -> c.owner |> Step.list() |> elem(1) |> Enum.find(&(&1["name"] == name(c))) end
    assert wait_for(fn -> Step.Runner.look() && row.()["error"] end) =~ "may not write"
    assert asked() == []
    {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", name(c), "write")
    assert wait_for(fn -> Step.Runner.look() && row.()["error"] =~ "429" end)
    refute node(c, "what is satay")["props"]["looked_up"]
  end

  test "a question of another kind is not for it", c do
    wiki()
    step(c)
    ask(c, "satay", %{"property" => "price"})
    ask(c, "riddim", %{"state" => "answered"})
    ask(c, "sate")
    looked_up(c, "sate")
    for s <- ["satay", "riddim"], do: refute(node(c, "what is #{s}")["props"]["looked_up"])
  end
end

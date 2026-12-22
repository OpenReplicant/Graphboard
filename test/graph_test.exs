defmodule Graphboard.GraphTest do
  use Graphboard.Case, async: true

  test "adding is all or nothing, and the same again changes nothing", %{ann: ann, board: b} do
    what = %{
      "origin" => "t",
      "nodes" => [thing("a"), thing("b")],
      "edges" => [link("a", "depends_on", "b"), link("a", "about", "nowhere")],
      "documents" => [%{"uri" => "u", "title" => "T", "text" => "words"}]
    }

    assert {:ok, %{"nodes" => 2, "edges" => 1, "documents" => 1, "missing" => [["Thing", "nowhere"]]}} =
             Graph.add(ann["id"], b, what)

    # told once no older transaction, such as another test's, is still running
    at =
      Enum.find_value(1..100, fn _ ->
        {:ok, r} = Changes.since(ann["id"], nil, 5000)
        if(length(r["changes"]) == 4, do: r["cursor"], else: Process.sleep(20) && nil)
      end)

    assert at
    assert {:ok, %{"nodes" => 0, "edges" => 0, "documents" => 0}} = Graph.add(ann["id"], b, what)
    assert {:ok, %{"changes" => []}} = Changes.since(ann["id"], at)
    assert {:error, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("c"), %{"type" => "NoSuchKind", "key" => "d"}]})
    assert id(ann, b, "c") == nil
  end

  test "what was confirmed stays so; what was provisional can be confirmed; properties are kept", %{ann: ann, board: b} do
    status = fn ->
      {:ok, r} =
        DB.as(ann["id"], fn -> DB.one("select status, props from graphboard.node where board = $1::text::uuid", [b]) end)

      r
    end

    add = &Graph.add(ann["id"], b, %{"nodes" => [thing("a", &1)]})
    add.(%{"status" => "provisional", "props" => %{"x" => 1}})
    assert status.()["status"] == "provisional"
    add.(%{"props" => %{"y" => 2}})
    assert %{"status" => "confirmed", "props" => %{"x" => 1, "y" => 2}} = status.()
    assert {:ok, %{"nodes" => 0}} = add.(%{"status" => "provisional"})
    assert status.()["status"] == "confirmed"
  end

  test "recall finds by words and by what is named, and says where it is from", %{ann: ann, board: b, n: n} do
    docs = [
      %{"uri" => "one", "title" => "Fruit", "text" => "Quinces are poached slowly.", "said_at" => "2026-01-01"},
      %{"uri" => "two", "title" => "Tools", "text" => "The lathe#{n} stands in the shed.", "said_at" => "2026-01-02"}
    ]

    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("lathe#{n}")], "documents" => docs})
    assert {:ok, %{"passages" => [%{"uri" => "one"} | _]}} = Graph.recall(ann["id"], "how do I poach a quince?")

    assert {:ok,
            %{"named" => [%{"name" => "lathe" <> _}], "passages" => [%{"uri" => "two", "said_at" => %DateTime{}} | _]}} =
             Graph.recall(ann["id"], "where is Lathe#{n}")

    # a changed document takes the place of the old one
    {:ok, _} = Graph.add(ann["id"], b, %{"documents" => [%{"uri" => "one", "title" => "Fruit", "text" => "Medlars."}]})
    assert {:ok, %{"passages" => []}} = Graph.recall(ann["id"], "quince")
  end

  test "what is about a named thing comes before what only has the words", %{ann: ann, board: b, n: n} do
    noise =
      for i <- 1..5,
          do: %{"uri" => "n#{i}", "text" => "What did the change change? The change changed vat#{n} changes."}

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("vat#{n}")],
        "documents" => noise ++ [%{"uri" => "about", "text" => "New lining.", "about" => ["Thing", "vat#{n}"]}]
      })

    assert {:ok, %{"passages" => [%{"uri" => "about"} | _]}} = Graph.recall(ann["id"], "what did vat#{n} change?")
  end

  test "a thing that becomes known later is tied to what named it before", %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "documents" => [%{"uri" => "old", "text" => "They spoke of the glass bell#{n} at length."}]
      })

    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("glass bell#{n}")]})
    assert {:ok, [%{"uri" => "old"}]} = Graph.said(ann["id"], id(ann, b, "glass bell#{n}"))
  end

  test "a rare word counts for more than a common one", %{ann: ann, board: b} do
    common = for i <- 1..6, do: %{"uri" => "c#{i}", "text" => "The engine is an engine, engine number #{i}."}

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "documents" =>
          common ++
            [
              %{
                "uri" => "rare",
                "text" =>
                  "One engine has a thermostat and quite a few other things that are also described in this passage."
              }
            ]
      })

    assert {:ok, %{"passages" => [%{"uri" => "rare"} | _]}} = Graph.recall(ann["id"], "engine thermostat")
  end

  test "a document ties what it is about to what it names, provisionally, unless a source has said how", %{
    ann: ann,
    board: b,
    n: n
  } do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("it#{n}"), thing("saw#{n}"), thing("axe#{n}")],
        "edges" => [link("it#{n}", "depends_on", "saw#{n}")]
      })

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "documents" => [%{"uri" => "d", "text" => "A saw#{n}, and an axe#{n}.", "about" => ["Thing", "it#{n}"]}]
      })

    {:ok, %{"edges" => edges}} = Graph.neighbours(ann["id"], [id(ann, b, "it#{n}")])

    assert [{"depends_on", "confirmed"}, {"mentions", "provisional"}] =
             edges |> Enum.map(&{&1["relation"], &1["status"]}) |> Enum.sort()
  end

  test "what is forgotten is gone with its links and words, for who may", %{ann: ann, bob: bob, board: b, n: n} do
    board = "anns#{n}"

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("urn#{n}"), thing("lid#{n}")],
        "edges" => [link("lid#{n}", "part_of", "urn#{n}")],
        "documents" => [%{"uri" => "d", "text" => "the urn#{n}"}]
      })

    lid = id(ann, b, "lid#{n}")
    assert {:error, :not_found} = Graph.forget(bob["id"], board, %{"nodes" => [["Thing", "urn#{n}"]]})
    Access.grant(ann["id"], board, bob["name"], "read")
    assert {:error, :forbidden} = Graph.forget(bob["id"], board, %{"nodes" => [["Thing", "urn#{n}"]]})
    Access.grant(ann["id"], board, bob["name"], "write")
    assert {:error, :forbidden} = Graph.forget(bob["id"], board, %{"all" => true})
    Changes.subscribe(b)

    assert {:ok, %{"nodes" => 1, "documents" => 1}} =
             Graph.forget(bob["id"], board, %{"nodes" => [["Thing", "urn#{n}"]], "documents" => ["d"]})

    # what was added may come first, by itself
    assert Enum.any?(1..3, fn _ ->
             assert_receive {Changes, ^b, changes}, 2000
             Enum.any?(changes, &(&1["op"] == "removed" and &1["what"] == "edge"))
           end)

    assert {:ok, %{"nodes" => [_], "edges" => []}} = Graph.neighbours(ann["id"], [lid])
    assert {:ok, %{"passages" => []}} = Graph.recall(ann["id"], "urn#{n}")
    assert {:ok, :ok} = Graph.forget(ann["id"], board, %{"all" => true})
    assert Access.boards(ann["id"]) == []
  end

  test "neighbours go as far as asked, nearest first, and no more than asked", %{ann: ann, board: b} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => for(k <- ~w(a b c d), do: thing(k)),
        "edges" => [link("a", "about", "b"), link("c", "about", "b"), link("c", "about", "d")]
      })

    names = fn opts ->
      {:ok, r} = Graph.neighbours(ann["id"], [id(ann, b, "a")], opts)
      Enum.map(r["nodes"], &{&1["name"], &1["distance"]})
    end

    assert names.(hops: 1) == [{"a", 0}, {"b", 1}]
    assert names.(hops: 3) == [{"a", 0}, {"b", 1}, {"c", 2}, {"d", 3}]
    assert length(names.(hops: 3, limit: 2)) == 2
  end

  test "a view is text with its sources, within the length asked for", %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("kiln#{n}", %{"props" => %{"title" => "for pots"}}), thing("clay")],
        "edges" => [link("kiln#{n}", "depends_on", "clay")],
        "documents" => [%{"uri" => "book:3", "text" => "The kiln#{n} is hot.", "said_at" => "2026-02-03"}]
      })

    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"text" => "is the kiln#{n} on?"})
    assert text =~ "**kiln#{n}** (Thing): for pots\n- depends on: clay\n> The kiln#{n} is hot. (book:3, 2026-02-03)"
    assert {:ok, %{"text" => ""}} = Graph.view(ann["id"], "about", %{"text" => "kiln#{n}", "max" => 20})
  end

  test "a graph query sees only what the one who asks may", %{ann: ann, bob: bob, board: b} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{"nodes" => [thing("p"), thing("q")], "edges" => [link("p", "depends_on", "q")]})

    assert %{"nodes" => _} = Graphboard.Index.make()
    q = "MATCH (a:node)-[r:depends_on]->(b:node) WHERE a.id = $id RETURN b.name AS name"
    params = %{"id" => id(ann, b, "p")}
    assert {:ok, [%{"name" => "q"}]} = Graph.gql(ann["id"], q, params)
    assert {:ok, []} = Graph.gql(bob["id"], q, params)
    assert {:error, _} = Graph.gql(ann["id"], "MATCH nonsense")
  end

  test "long texts are cut where a paragraph or a sentence ends, and nothing is lost" do
    text =
      Enum.map_join(1..60, "\n\n", fn i ->
        "Paragraph #{i} says a thing. " <> String.duplicate("And more of it. ", rem(i, 9))
      end) <> "\n\n" <> String.duplicate("x", 5000)

    pieces = Graph.passages(text)
    squash = &String.replace(&1, ~r/\s/, "")
    assert pieces |> Enum.map_join(&elem(&1, 1)) |> squash.() == squash.(text)
    assert Enum.all?(pieces, &(String.length(elem(&1, 1)) <= 2400))
    assert Graph.passages("  \n\n ") == []

    assert [{"", "First."}, {"A", "# A\nx"}, {"A > B", "## B\ny"}, {"C", "# C\nz"}] =
             Graph.passages("First.\n\n# A\nx\n## B\ny\n\n# C\nz")
  end
end

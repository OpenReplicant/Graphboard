defmodule Graphboard.ConceptsTest do
  use Graphboard.Case, async: true
  alias Graphboard.Vocabulary

  defp of(type, key, more \\ %{}), do: Map.merge(%{"type" => type, "key" => key}, more)
  defp join(a, relation, b), do: %{"source" => a, "relation" => relation, "target" => b}

  test "a thing is found by every word for it, and no longer by one it lost", %{ann: ann, bob: bob, board: b, n: n} do
    named = fn who, text ->
      {:ok, r} = DB.as(who["id"], fn -> Graphboard.Names.in_text(text) end)
      Enum.map(r, & &1["key"])
    end

    # what was written before the word was known is tied to the thing when it is
    {:ok, _} = Graph.add(ann["id"], b, %{"documents" => [%{"uri" => "u", "text" => "The gate way#{n} was down."}]})
    add = &Graph.add(ann["id"], b, %{"nodes" => [thing("Bifrost#{n}", %{"props" => %{"labels" => &1}})]})
    assert {:ok, _} = add.(["gate way#{n}", "GW#{n}", 7, nil])
    assert named.(ann, "is the Gate Way#{n} up?") == ["Bifrost#{n}"]
    assert named.(ann, "gw#{n}") == ["Bifrost#{n}"]
    assert named.(bob, "gw#{n}") == []
    assert {:ok, [%{"text" => "The gate way" <> _}]} = Graph.said(ann["id"], id(ann, b, "Bifrost#{n}"))
    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"text" => "gw#{n}"})
    assert text =~ "- also called: gate way#{n}; GW#{n}\n"

    assert {:ok, _} = add.(["front door#{n}"])
    assert named.(ann, "gw#{n}") == []
    assert named.(ann, "front door#{n}") == ["Bifrost#{n}"]
    assert named.(ann, "bifrost#{n}") == ["Bifrost#{n}"]
  end

  test "a link joins only what it may, and says what that is", %{ann: ann, board: b} do
    add = fn edge ->
      Graph.add(ann["id"], b, %{
        "nodes" => [of("Flow", "f"), of("Port", "p"), of("Item", "i"), of("Concept", "c"), thing("t")],
        "edges" => [edge]
      })
    end

    assert {:ok, %{"edges" => 1}} = add.(join(["Flow", "f"], "flows_from", ["Port", "p"]))
    assert {:ok, %{"edges" => 1}} = add.(join(["Thing", "t"], "is_a", ["Concept", "c"]))
    assert {:error, why} = add.(join(["Flow", "f"], "flows_from", ["Item", "i"]))
    assert why =~ "flows_from does not go from Flow to Item, but from Flow to Part, or from Flow to Port"
    assert {:error, _} = add.(join(["Concept", "c"], "is_a", ["Thing", "t"]))
  end

  test "an admin adds a vocabulary; a narrower kind goes where the wider one may", %{
    owner: owner,
    ann: ann,
    board: b,
    n: n
  } do
    [pact, deal, with_] = for w <- ["Pact", "Deal", "with"], do: "#{w}#{n}"

    given = %{
      "name" => "v#{n}",
      "about" => "agreements",
      "terms" => [
        %{"name" => deal, "kind" => "thing", "parent" => pact},
        %{"name" => pact, "kind" => "thing", "about" => "an agreement"},
        %{"name" => with_, "kind" => "link", "ends" => [[pact, "Author"]]}
      ]
    }

    assert {:error, :forbidden} = Vocabulary.add(ann["id"], given)
    assert {:ok, %{"terms" => 3}} = Vocabulary.add(owner, given)
    assert {:ok, %{"terms" => 3}} = Vocabulary.add(owner, given)
    # a kind of another vocabulary is not taken over, and nothing of that call stays
    assert {:error, why} =
             Vocabulary.add(owner, %{
               "name" => "w#{n}",
               "terms" => [%{"name" => "X#{n}", "kind" => "thing"}, %{"name" => pact, "kind" => "thing"}]
             })

    assert why =~ "#{pact} is there already"
    {:ok, all} = Vocabulary.list(ann["id"])
    assert %{"terms" => 3, "about" => "agreements"} = Enum.find(all, &(&1["name"] == "v#{n}"))
    refute Enum.any?(all, &(&1["name"] == "w#{n}"))

    add = fn a, z ->
      Graph.add(ann["id"], b, %{
        "nodes" => [of(deal, "d"), of("Author", "z"), thing("t")],
        "edges" => [join(a, with_, z)]
      })
    end

    assert {:ok, %{"edges" => 1}} = add.([deal, "d"], ["Author", "z"])
    assert {:error, _} = add.(["Thing", "t"], ["Author", "z"])
  end

  test "a board keeps to its vocabularies, for whoever manages it", %{ann: ann, bob: bob, board: b, n: n} do
    on = "anns#{n}"
    assert {:error, :not_found} = Vocabulary.keep(bob["id"], on, ["systems"])
    Access.grant(ann["id"], on, bob["name"], "write")
    assert {:error, :forbidden} = Vocabulary.keep(bob["id"], on, ["systems"])
    assert {:error, "there is no vocabulary nope"} = Vocabulary.keep(ann["id"], on, ["nope"])
    assert {:ok, :ok} = Vocabulary.keep(ann["id"], on, ["systems"])

    add = &Graph.add(bob["id"], b, %{"nodes" => [of(&1, "x")]})
    for kind <- ["Part", "Concept", "Thing"], do: assert({:ok, %{"nodes" => 1}} = add.(kind))
    assert {:error, why} = add.("Decision")
    assert why =~ "this board does not use Decision, which is of the vocabulary work"
    assert {:ok, :ok} = Vocabulary.keep(ann["id"], on, [])
    assert {:ok, %{"nodes" => 1}} = add.("Decision")
  end

  test "what stops when this stops: only those links, that way, to the end", %{ann: ann, board: b} do
    chain = for i <- 1..8, do: link("s#{i}", "depends_on", "s#{i - 1}")

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("note"), thing("under") | for(i <- 0..8, do: thing("s#{i}"))],
        "edges" => [
          link("s0", "depends_on", "under"),
          link("note", "mentions", "s0"),
          link("s8", "depends_on", "s0") | chain
        ]
      })

    near = fn opts ->
      {:ok, r} = Graph.neighbours(ann["id"], [id(ann, b, "s0")], opts)
      for x <- r["nodes"], x["distance"] > 0, into: %{}, do: {x["key"], x["distance"]}
    end

    stops = near.(links: ["depends_on"], way: "in")
    assert Map.keys(stops) == for(i <- 1..8, do: "s#{i}")
    # the shortest way counts, also in a ring
    assert stops["s8"] == 1 and stops["s7"] == 7 and stops["s4"] == 4
    assert near.(links: ["depends_on"], way: "out") == %{"under" => 1}
    assert near.(links: ["mentions"]) == %{"note" => 1}
    assert near.(links: ["depends_on"], way: "in", hops: 1) |> Map.keys() == ["s1", "s8"]
    assert near.(vocabularies: ["systems"]) == %{}
    assert near.([]) |> Map.keys() == ["note", "s1", "s8", "under"]

    for bad <- [[links: ["likes"]], [vocabularies: ["nope"]], [links: ["about"], way: "up"], [links: []]],
        do: assert({:error, _} = Graph.neighbours(ann["id"], [id(ann, b, "s0")], bad))

    {:ok, text} =
      Graphboard.Web.MCP.Tools.call(ann["id"], "about", %{
        "things" => [id(ann, b, "s0")],
        "links" => ["depends_on"],
        "way" => "in"
      })

    assert text =~ "- s4 (Thing, 4 away" and not (text |> String.split("Linked things") |> List.last() =~ "note")
  end
end

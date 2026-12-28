defmodule Graphboard.BeliefTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Action, Belief, Expectation, World}

  setup %{ann: ann, board: b} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => Enum.map(~w(INV-1 INV-2 INV-3 ada bob cy sheet), &thing/1)})
    :ok
  end

  defp on(n), do: "2026-12-#{String.pad_leading("#{n}", 2, "0")}T12:00:00Z"

  defp says(who, value, more \\ %{}),
    do:
      Map.merge(
        %{"thing" => ["Thing", "INV-1"], "property" => "Amount", "value" => value, "source" => ["Thing", who]},
        more
      )

  defp state(%{ann: ann, board: b}, said) do
    {:ok, settled} = Belief.state(ann["id"], b, said)
    settled
  end

  defp rule(%{ann: ann, board: b}, rule), do: {:ok, _} = Belief.rule(ann["id"], b, rule)

  # each value with how far it is believed
  defp believed(%{ann: ann, board: b}, asked \\ %{}, thing \\ "INV-1") do
    {:ok, %{"answers" => answers}} = Belief.of(ann["id"], b, ["Thing", thing], "Amount", asked)
    for a <- answers, do: {a["value"], a["p"]}
  end

  # what all that reads what is so now goes by
  defp now(%{ann: ann, board: b}, thing \\ "INV-1") do
    sql =
      "select o.value from graphboard.observation o join graphboard.node n on n.id = o.node where o.board = $1::text::uuid and n.key = $2 and o.property = 'Amount' order by o.at desc, o.id desc limit 1"

    {:ok, o} = DB.as(ann["id"], fn -> DB.one(sql, [b, thing]) end)
    o && o["value"]
  end

  defp questions(%{ann: ann, board: b}) do
    sql = "select id, name, props from graphboard.node where board = $1::text::uuid and type = 'Question' order by name"
    {:ok, q} = DB.as(ann["id"], fn -> DB.all(sql, [b]) end)
    q
  end

  defp trust(%{ann: ann, board: b}) do
    {:ok, all} = Belief.sources(ann["id"], b)
    for s <- all, into: %{}, do: {s["name"], s["trust"]}
  end

  test "a value may be as long as a note, and no longer", c do
    assert [%{"value" => _}] = state(c, [says("ada", String.duplicate("a", 2000))]) |> List.wrap() |> Enum.take(1)
    assert {:error, _} = Belief.state(c.ann["id"], c.board, [says("ada", String.duplicate("b", 2001))])
  end

  test "without a choice the newest word is believed, also when an older one is told later", c do
    state(c, [says("ada", "900", %{"at" => on(5)})])
    assert now(c) == "900"
    state(c, [says("bob", "620", %{"at" => on(9)})])
    assert now(c) == "620"
    state(c, [says("cy", "100", %{"at" => on(2)})])
    assert now(c) == "620"
    assert questions(c) == []
    {:ok, %{"text" => text}} = Graph.view(c.ann["id"], "about", %{"ids" => [id(c.ann, c.board, "INV-1")]})
    assert text =~ "Amount is said to be: 620 ("
    assert text =~ "900 ("
  end

  test "how far it is believed: alone as far as trusted, two agree to more, against each other to less", c do
    rule(c, %{"resolve" => "weighed", "trust" => 0.5})

    # the cases of the kernel's first belief model (OpenReplicant/kernel, eval/belief-v0), each with what is another here
    state(c, [says("ada", "v1")])
    assert believed(c) == [{"v1", 0.5}]
    state(c, [says("bob", "v2")])
    assert Enum.sort(believed(c)) == [{"v1", 0.333}, {"v2", 0.333}]
    state(c, [says("cy", " V1 ")])
    assert [{_, 0.6}, {"v2", 0.2}] = believed(c)
    # who says it again says nothing new
    state(c, [says("cy", "v1", %{"evidence" => "another paper"}), says("cy", "v1")])
    assert [{_, 0.6}, {"v2", 0.2}] = believed(c)
    # taken back, it does not count
    state(c, [%{says("cy", nil) | "value" => nil} |> Map.put("taken_back", true)])
    assert Enum.sort(believed(c)) == [{"v1", 0.333}, {"v2", 0.333}]
  end

  test "copies of one paper are one word, and a guess counts for less than what was said", c do
    rule(c, %{"resolve" => "weighed", "trust" => 0.5})

    state(c, [
      says("ada", "v1"),
      says("bob", "v2", %{"evidence" => "sha:9"}),
      says("cy", "v2", %{"evidence" => "sha:9"})
    ])

    assert Enum.sort(believed(c)) == [{"v1", 0.333}, {"v2", 0.333}]
    state(c, [says("bob", "v3", %{"sure" => 0.2}), says("cy", "v3", %{"sure" => 0.2})])
    assert [{"v1", a}, {"v3", b}] = believed(c)
    assert a > b and b > 0
    assert now(c) == "v1"
  end

  test "what is too close is a question, and its answer settles others by whom it makes trusted", c do
    rule(c, %{"resolve" => "weighed"})
    more = %{"thing" => ["Thing", "INV-2"]}
    assert [%{"settled" => true}, _] = state(c, [says("ada", "900"), says("ada", "10", more)])
    assert [%{"settled" => false}, %{"settled" => false}] = state(c, [says("bob", "620"), says("bob", "20", more)])
    # until then it stays as it was
    assert {now(c), now(c, "INV-2")} == {"900", "10"}

    assert [%{"name" => "What is Amount of INV-1?", "id" => q, "props" => %{"state" => "open", "title" => title}}, _] =
             questions(c)

    assert title =~ "900 (44 %, ada)" and title =~ "620 (44 %, bob)"

    # a person answers, or an agent proposes to
    {:ok, _} = Action.allow(c.ann["id"], c.board, "answer it")

    {:ok, %{"state" => "done"}} =
      Action.act(c.ann["id"], c.board, %{"action" => "answer it", "thing" => q, "inputs" => %{"answer" => "620"}})

    assert now(c) == "620"
    assert %{"ada" => a, "bob" => b} = trust(c)
    assert_in_delta a, 1.6 / 3, 0.001
    assert_in_delta b, 2.6 / 3, 0.001
    assert now(c, "INV-2") == "20"
    assert ["answered", "settled"] = for(q <- questions(c), do: q["props"]["state"])
    # answered another way, that is what counts
    {:error, why} =
      Action.act(c.ann["id"], c.board, %{"action" => "answer it", "thing" => q, "inputs" => %{"answer" => "900"}})

    assert why =~ "does not fit"
  end

  test "after an answer what was said before is over, and what is said later counts again", c do
    rule(c, %{"resolve" => "weighed"})
    state(c, [says("ada", "900"), says("bob", "620")])
    [%{"id" => q}] = questions(c)

    {:ok, _} =
      World.observe(c.ann["id"], c.board, [%{"thing" => q, "property" => "answer", "value" => "700", "acted" => true}])

    assert now(c) == "700"
    state(c, [says("cy", "900", %{"at" => on(1)})])
    assert now(c) == "700"
    state(c, [says("cy", "900")])
    assert now(c) == "900"
  end

  test "the most trusted: one word of theirs against two of others, also when it is older", c do
    rule(c, %{"resolve" => "trusted"})
    {:ok, %{"trust" => 0.95}} = Belief.trust(c.ann["id"], c.board, ["Thing", "ada"], 0.95)

    state(c, [
      says("ada", "900", %{"at" => on(1)}),
      says("bob", "620", %{"at" => on(5)}),
      says("cy", "620", %{"at" => on(6)})
    ])

    assert now(c) == "900"
    # and weighed, on the same words, the two are not outdone by so much
    rule(c, %{"resolve" => "weighed", "margin" => 0})
    assert now(c) == "620"
    {:ok, _} = Belief.trust(c.ann["id"], c.board, ["Thing", "ada"], 0.99)
    assert now(c) == "900"
  end

  test "what was said long ago counts for less, when the board says so", c do
    long = DateTime.utc_now() |> DateTime.add(-60, :day) |> DateTime.to_iso8601()
    rule(c, %{"resolve" => "weighed"})
    state(c, [says("ada", "900", %{"at" => long}), says("bob", "620")])
    assert [%{"props" => %{"state" => "open"}}] = questions(c)
    rule(c, %{"half_life" => 30})
    assert now(c) == "620"
    assert [%{"props" => %{"state" => "settled", "settled_as" => "620"}}] = questions(c)
  end

  test "as it was known then, and what was so then", c do
    state(c, [says("ada", "900", %{"at" => on(1)})])
    before = DateTime.utc_now() |> DateTime.to_iso8601()
    state(c, [says("bob", "620", %{"at" => on(3)}), says("cy", "100", %{"at" => on(2)})])
    assert [{"620", _} | _] = believed(c)
    assert [{"900", _}] = believed(c, %{"known" => before})
    assert [{"100", _}, {"900", _}] = believed(c, %{"valid" => on(2)})
    state(c, [Map.put(says("bob", "620"), "taken_back", true)])
    assert now(c) == "100"
  end

  test "to have looked is one more word where others have said something; to have done it is so", c do
    rule(c, %{"resolve" => "weighed"})
    state(c, [says("ada", "900"), says("bob", "900")])
    look = %{"thing" => ["Thing", "INV-1"], "property" => "Amount", "value" => "1"}
    {:ok, _} = World.observe(c.ann["id"], c.board, [look])
    assert now(c) == "900"
    {:ok, _} = World.observe(c.ann["id"], c.board, [Map.put(look, "acted", true)])
    assert now(c) == "1"
    # nobody has said anything of this one
    {:ok, _} = World.observe(c.ann["id"], c.board, [%{look | "thing" => ["Thing", "INV-3"]}])
    assert now(c, "INV-3") == "1"
  end

  test "what is believed is what an expectation goes by", c do
    %{ann: ann, board: b} = c
    rule(c, %{"resolve" => "trusted"})
    {:ok, _} = Belief.trust(ann["id"], b, ["Thing", "sheet"], 0.95)
    paid = fn who, v -> says(who, v, %{"property" => "paid"}) end
    state(c, [paid.("sheet", "no"), paid.("ada", "yes")])

    want = %{
      "name" => "paid",
      "of" => %{"type" => "Thing", "key" => "INV-1"},
      "until" => %{"property" => "paid", "is" => "yes"}
    }

    assert {:ok, %{"things" => %{"missing" => 1}}} = Expectation.set(ann["id"], b, want)
    # ahead by too little it is not settled, and stays as it was
    {:ok, _} = Belief.trust(ann["id"], b, ["Thing", "ada"], 0.98)
    assert {:ok, %{"things" => %{"missing" => 1}}} = Expectation.set(ann["id"], b, want)
    {:ok, _} = Belief.trust(ann["id"], b, ["Thing", "sheet"], 0.5)
    assert {:ok, %{"things" => %{"met" => 1}}} = Expectation.set(ann["id"], b, want)
  end

  test "who may: to say takes write, to choose whom to trust takes manage, and nobody speaks as another", c do
    %{ann: ann, bob: bob, board: b, n: n} = c
    assert {:error, _} = Belief.state(bob["id"], b, [says("ada", "1")])
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    assert {:error, :forbidden} = Belief.state(bob["id"], b, [says("ada", "1")])
    Access.grant(ann["id"], "anns#{n}", bob["name"], "write")
    assert {:ok, _} = Belief.state(bob["id"], b, [says("ada", "1")])
    assert {:error, :forbidden} = Belief.trust(bob["id"], b, ["Thing", "ada"], 0.9)
    assert {:error, :forbidden} = Belief.rule(bob["id"], b, %{"resolve" => "trusted"})
    assert {:ok, %{"resolve" => "newest"}} = Belief.rule(bob["id"], b)

    for sql <- [
          "insert into graphboard.statement (board, node, property, value, by) select board, node, property, value, '#{ann["id"]}' from graphboard.statement",
          "update graphboard.statement set value = '2'",
          "delete from graphboard.statement",
          "insert into graphboard.trust (board, who, trust) select board, said_by, 0.9 from graphboard.statement"
        ] do
      assert {:error, :forbidden} = DB.as(bob["id"], fn -> DB.all(sql) end), sql
    end

    # a source on another board is not there
    {:ok, _} = Graph.add(bob["id"], c.bobs, %{"nodes" => [thing("his")]})
    his = id(bob, c.bobs, "his")
    assert {:error, _} = Belief.state(ann["id"], b, [%{says("ada", "1") | "source" => his}])
  end

  test "what cannot be is refused, and all of it", c do
    %{ann: ann, board: b} = c

    for bad <- [
          %{"sure" => 0},
          %{"sure" => 2},
          %{"value" => 3},
          %{"property" => nil},
          %{"source" => ["Thing", "nobody"]}
        ],
        do: assert({:error, _} = Belief.state(ann["id"], b, [says("ada", "1"), Map.merge(says("bob", "2"), bad)]))

    assert believed(c) == []

    for bad <- [%{"resolve" => "loudest"}, %{"margin" => 2}, %{"weight" => 0}],
        do: assert({:error, _} = Belief.rule(ann["id"], b, bad))

    for bad <- [0, 1, "much"], do: assert({:error, _} = Belief.trust(ann["id"], b, ["Thing", "ada"], bad))
  end

  test "forgotten with the thing, and with who said it", c do
    %{ann: ann, board: b, n: n} = c
    state(c, [says("ada", "1"), says("bob", "2")])
    {:ok, _} = Graph.forget(ann["id"], "anns#{n}", %{"nodes" => [["Thing", "ada"]]})
    assert [{"2", _}] = believed(c)
    {:ok, _} = Graph.forget(ann["id"], "anns#{n}", %{"nodes" => [["Thing", "INV-1"]]})
    assert {:ok, []} = Belief.sources(ann["id"], b)
  end

  test "when it was so is apart from when it was said", c do
    leeds = says("ada", "Leeds", %{"at" => on(1)})
    state(c, [leeds])
    state(c, [says("ada", "Bradford", %{"at" => on(9), "valid_from" => on(5)})])
    assert now(c) == "Bradford"
    assert [{"Leeds", _}] = believed(c, %{"valid" => on(4)})
    # said on the 9th, so as it was known; so on the 6th already
    assert [{"Bradford", _}] = believed(c, %{"valid" => on(6)})

    # who only adds until when it was so has not said that it is so again
    state(c, [says("ada", "Leeds", %{"at" => on(10), "valid_to" => on(5)})])
    assert now(c) == "Bradford"
    assert [{"Bradford", _}] = believed(c)
    assert [{"Leeds", _}] = believed(c, %{"valid" => "2026-11-01T00:00:00Z"})

    {:ok, %{"history" => all}} = Belief.of(c.ann["id"], c.board, ["Thing", "INV-1"], "Amount", %{"history" => true})
    assert ["Leeds", "Leeds", "Bradford"] == Enum.map(all, & &1["value"])
  end

  test "what has ended is not believed, and one source's end takes nothing from another", c do
    state(c, [says("ada", "Leeds", %{"at" => on(1)})])
    state(c, [says("ada", "Leeds", %{"at" => on(3), "valid_to" => on(2)})])
    assert believed(c) == []
    state(c, [says("bob", "York", %{"at" => on(1)})])
    assert [{"York", _}] = believed(c)
    # of two times with one value each stays
    state(c, [
      says("cy", "Hull", %{"valid_from" => on(1), "valid_to" => on(2)}),
      says("cy", "Hull", %{"valid_from" => on(4), "valid_to" => on(5)})
    ])

    for {day, there} <- [{1, true}, {3, false}, {4, true}, {6, false}],
        do: assert(Enum.any?(believed(c, %{"valid" => on(day)}), &match?({"Hull", _}, &1)) == there)
  end

  test "what is told of a time to come is so once that has come", c do
    soon = DateTime.add(DateTime.utc_now(), 1_500, :millisecond)
    state(c, [says("ada", "York", %{"valid_from" => DateTime.to_iso8601(soon)})])
    assert now(c) == nil
    state(c, [says("ada", "Leeds")])
    assert now(c) == "Leeds"
    Process.sleep(1_800)
    Belief.turned(~U[2000-01-01 00:00:00Z])
    assert now(c) == "York"
  end

  test "a link is followed while it is so", c do
    link =
      &%{
        "edges" => [
          Map.merge(%{"source" => ["Thing", "ada"], "relation" => "part_of", "target" => ["Thing", "bob"]}, &1)
        ]
      }

    add = fn more ->
      {:ok, %{"edges" => n}} = Graph.add(c.ann["id"], c.board, link.(more))
      n
    end

    ada = id(c.ann, c.board, "ada")

    near = fn opts ->
      {:ok, %{"edges" => e}} = Graph.neighbours(c.ann["id"], [ada], opts)
      length(e)
    end

    assert add.(%{"valid_from" => on(1), "valid_to" => on(5)}) == 1
    assert add.(%{"valid_from" => on(1), "valid_to" => on(5)}) == 0
    # told again without a time, it keeps the one it has
    assert add.(%{}) == 0
    assert near.([]) == 0
    assert near.(valid: on(3)) == 1
    assert near.(valid: on(5)) == 0
    assert add.(%{"valid_to" => "infinity"}) == 1
    assert add.(%{"valid_to" => "infinity"}) == 0
    assert near.([]) == 1
  end
end

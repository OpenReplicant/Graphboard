defmodule Graphboard.WorldTest do
  use Graphboard.Case, async: true
  alias Graphboard.World

  # what is told of a small system: `d` of the gateway, which depends on the model; `t` seconds after the start
  defp tell(ann, b, t, seen) do
    at = DateTime.add(~U[2026-12-01 10:00:00Z], round(t * 1000), :millisecond) |> DateTime.to_iso8601()

    {:ok, r} =
      World.observe(
        ann["id"],
        b,
        for(
          {thing, property, value} <- seen,
          do: %{
            "thing" => ["Thing", thing],
            "property" => property,
            "value" => value,
            "at" => at,
            "acted" => property == "running"
          }
        )
      )

    r
  end

  defp all(things, value), do: for(t <- things, do: {t, "works", value})

  defp system(ann, b, links) do
    things = ["model", "gateway", "assistant", "page", "notes"]

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => Enum.map(things, &thing/1),
        "edges" => for({x, y} <- links, do: link(x, "depends_on", y))
      })

    stop = %{
      "name" => "stops",
      "when" => %{"running" => "no"},
      "links" => ["depends_on"],
      "then" => %{"works" => "no"},
      "within" => 10
    }

    {:ok, %{"id" => _}} = World.rule(ann["id"], b, stop)
    tell(ann, b, 0, all(things, "yes"))
    things
  end

  @links [{"gateway", "model"}, {"assistant", "gateway"}, {"page", "assistant"}]

  # stopped at `t`, looked at 2 and 12 seconds later, started again at 20, all well at 30
  defp trial(ann, b, things, t, stop, down) do
    r = tell(ann, b, t, [{stop, "running", "no"}])
    tell(ann, b, t + 2, all(down, "no") ++ all(things -- down, "yes"))
    tell(ann, b, t + 12, all(down, "no") ++ all(things -- down, "yes"))
    tell(ann, b, t + 20, [{stop, "running", "yes"}])
    tell(ann, b, t + 30, all(things, "yes"))
    for p <- r["predictions"], into: %{}, do: {p["name"], p["p"]}
  end

  test "what is predicted, whether it held, and how sure it is of it the next time", %{ann: ann, board: b} do
    things = system(ann, b, @links)
    first = trial(ann, b, things, 100, "gateway", ["gateway", "assistant", "page"])
    assert first == %{"gateway" => 0.8, "assistant" => 0.8, "page" => 0.8}
    # the page has a copy of its own now, and goes on
    for i <- 1..5, do: trial(ann, b, things, 100 + 100 * i, "gateway", ["gateway", "assistant"])

    {:ok, said} = World.expect(ann["id"], b, ["Thing", "gateway"], "running", "no")
    p = Map.new(said, &{&1["name"], &1["p"]})
    assert p["assistant"] > 0.85 and p["page"] < 0.5 and p["gateway"] > 0.9
    refute is_map_key(p, "model") or is_map_key(p, "notes")

    assert {:ok, [%{"name" => "stops", "settled" => 18, "held" => 13, "brier" => brier}]} = World.score(ann["id"], b)
    assert brier < 0.25
    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [id(ann, b, "gateway")]})
    assert text =~ "- now works: yes, since 2026-12-01"
  end

  test "a link that was missing is learned, only the nearest, and is then predicted", %{ann: ann, board: b} do
    things = system(ann, b, @links -- [{"assistant", "gateway"}])
    down = ["gateway", "assistant", "page"]
    assert trial(ann, b, things, 100, "gateway", down) == %{"gateway" => 0.8}
    assert {:ok, %{"missing" => []}} = World.learn(ann["id"], b)
    trial(ann, b, things, 200, "gateway", down)

    assert {:ok,
            %{
              "missing" => [
                %{"source" => "assistant", "relation" => "depends_on", "target" => "gateway", "seen" => 2, "of" => 2}
              ]
            }} =
             World.learn(ann["id"], b)

    assert {:ok, %{"missing" => []}} = World.learn(ann["id"], b)
    assert Map.keys(trial(ann, b, things, 300, "gateway", down)) == ["assistant", "gateway", "page"]
  end

  test "a link that a person said no to is not learned again, nor guessed back, but may be stated", %{
    ann: ann,
    board: b
  } do
    things = system(ann, b, @links -- [{"assistant", "gateway"}])
    down = ["gateway", "assistant", "page"]
    for t <- [100, 200], do: trial(ann, b, things, t, "gateway", down)
    assert {:ok, %{"missing" => [_]}} = World.learn(ann["id"], b)

    sql = """
    select e.status, e.props from graphboard.edge e join graphboard.node s on s.id = e.source join graphboard.node t on t.id = e.target
     where e.board = $1::text::uuid and s.key = 'assistant' and t.key = 'gateway'
    """

    there = fn ->
      {:ok, rows} = DB.as(ann["id"], fn -> DB.all(sql, [b]) end)
      rows
    end

    said = fn status, more ->
      edge = Map.merge(link("assistant", "depends_on", "gateway"), Map.merge(more, %{"status" => status}))
      {:ok, %{"edges" => n}} = Graph.add(ann["id"], b, %{"edges" => [edge]})
      n
    end

    [%{"props" => props}] = there.()
    assert said.("retired", %{"props" => %{"seen" => 9}}) == 1
    assert there.() == [%{"status" => "retired", "props" => props}]
    # and the stream says so, once the transactions of other tests let it
    wait_for(fn ->
      {:ok, %{"changes" => changes}} = Changes.since(ann["id"], nil, 1_000)
      Enum.any?(changes, &match?(%{"op" => "changed", "what" => "edge", "data" => %{"status" => "retired"}}, &1))
    end)

    assert said.("retired", %{}) == 0

    for t <- [300, 400] do
      trial(ann, b, things, t, "gateway", down)
      assert {:ok, %{"missing" => []}} = World.learn(ann["id"], b)
    end

    assert said.("provisional", %{}) == 0
    assert [%{"status" => "retired"}] = there.()
    assert said.("confirmed", %{}) == 1
    assert [%{"status" => "confirmed"}] = there.()

    # of a link that is not there nothing is made
    edge = Map.put(link("notes", "depends_on", "model"), "status", "retired")
    assert {:ok, %{"edges" => 0, "missing" => []}} = Graph.add(ann["id"], b, %{"edges" => [edge]})
  end

  test "a link that promises what never comes is told, and stays", %{ann: ann, board: b} do
    things = system(ann, b, [{"notes", "model"} | @links])
    for i <- 1..3, do: trial(ann, b, things, 100 * i, "model", ["model", "gateway", "assistant", "page"])

    assert {:ok, %{"doubtful" => [%{"source" => "model", "target" => "notes", "looked" => 3}], "missing" => []}} =
             World.learn(ann["id"], b)

    {:ok, said} = World.expect(ann["id"], b, ["Thing", "model"], "running", "no")
    assert %{"distance" => 1, "seen" => 3, "p" => p} = Enum.find(said, &(&1["name"] == "notes"))
    assert p < 0.4
  end

  test "what is learned of one is a first guess for another of the same concept, and not for one of another", %{
    ann: ann,
    board: b
  } do
    servers = for i <- 1..3, do: "server#{i}"
    users = for i <- 1..3, do: "user#{i}"
    concept = fn key -> %{"type" => "Concept", "key" => key} end
    is_a = fn t, c -> %{"source" => ["Thing", t], "relation" => "is_a", "target" => ["Concept", c]} end

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" =>
          Enum.map(["old", "asks" | servers ++ users], &thing/1) ++
            [concept.("server"), concept.("careful"), concept.("careless")],
        "edges" =>
          Enum.map(servers, &is_a.(&1, "server")) ++
            [is_a.("user1", "careful"), is_a.("user2", "careful"), is_a.("user3", "careless")] ++
            for(i <- 1..3, do: link("user#{i}", "depends_on", "server#{i}")) ++ [link("asks", "depends_on", "old")]
      })

    rule = %{
      "name" => "stops",
      "when" => %{"running" => "no"},
      "links" => ["depends_on"],
      "then" => %{"works" => "no"},
      "within" => 10
    }

    World.rule(ann["id"], b, rule)
    things = ["old", "asks" | servers ++ users]
    tell(ann, b, 0, all(things, "yes"))
    # a careful user goes on without its server, a careless one does not
    for i <- 1..5, do: trial(ann, b, things, 100 * i, "server1", ["server1"])
    for i <- 6..10, do: trial(ann, b, things, 100 * i, "server3", ["server3", "user3"])

    p = fn server, user ->
      {:ok, said} = World.expect(ann["id"], b, ["Thing", server], "running", "no")
      Enum.find(said, &(&1["name"] == user))
    end

    assert %{"seen" => 0, "p" => low} = p.("server2", "user2")
    assert low < 0.3
    assert %{"seen" => 0, "p" => middle} = p.("old", "asks")
    assert middle > 0.3 and middle < 0.7
  end

  test "undone before the time was over, or not looked at: not counted; and nothing is predicted that is so already", %{
    ann: ann,
    board: b
  } do
    things = system(ann, b, @links)
    tell(ann, b, 100, [{"gateway", "running", "no"}])
    tell(ann, b, 103, [{"gateway", "running", "yes"}])
    tell(ann, b, 120, all(things, "yes"))
    assert {:ok, []} = World.score(ann["id"], b)
    tell(ann, b, 200, [{"gateway", "running", "no"}])
    tell(ann, b, 205, all(["gateway"], "no"))
    assert {:ok, [%{"settled" => 1, "held" => 1}]} = World.score(ann["id"], b)
    assert %{"predictions" => made} = tell(ann, b, 300, [{"model", "running", "no"}])
    assert made |> Enum.map(& &1["name"]) |> Enum.sort() == ["assistant", "model", "page"]
  end

  test "only for whoever may, and only of what is there", %{ann: ann, bob: bob, board: b, bobs: bobs, n: n} do
    system(ann, b, @links)
    seen = fn thing -> [%{"thing" => thing, "property" => "works", "value" => "no"}] end
    assert {:error, "not there: Thing/nobody"} = World.observe(ann["id"], b, seen.(["Thing", "nobody"]))
    # her thing, on his own board: to him it is not there
    assert {:error, _} = World.observe(bob["id"], bobs, seen.(id(ann, b, "model")))
    assert {:error, _} = World.observe(bob["id"], b, seen.(["Thing", "model"]))
    assert {:ok, []} = World.score(bob["id"], b)
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    assert {:ok, [_ | _]} = World.expect(bob["id"], b, ["Thing", "gateway"], "running", "no")
    assert {:error, :forbidden} = World.observe(bob["id"], b, seen.(["Thing", "model"]))

    assert {:error, _} =
             World.rule(ann["id"], b, %{"name" => "x", "when" => %{}, "then" => %{"a" => "b"}, "within" => 1})
  end
end

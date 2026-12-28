defmodule Graphboard.PolicyTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Condition, Policy, Step}

  # a door that opens in a house where somebody sleeps
  defp policy(more \\ %{}) do
    Map.merge(
      %{
        "on" => [
          %{
            "all" => [
              %{"field" => "data.props.status", "eq" => "open"},
              %{"not" => %{"field" => "old.props.status", "eq" => "open"}}
            ]
          }
        ],
        "where" => [
          %{"as" => "house", "of" => "thing", "link" => "part_of"},
          %{
            "as" => "sleeper",
            "of" => "house",
            "link" => "about",
            "way" => "in",
            "when" => %{"field" => "props.asleep", "eq" => "yes"}
          }
        ],
        "give" => %{
          "type" => "door.opened",
          "data" => %{
            "text" => "{thing.name} in {house.name} is {thing.status}, was {old.status}: {sleeper.name}",
            "n" => 1
          }
        }
      },
      more
    )
  end

  defp put(c, nodes, edges \\ []), do: {:ok, _} = Graph.add(c.ann["id"], c.board, %{"nodes" => nodes, "edges" => edges})
  defp door(status, more \\ %{}), do: thing("door", Map.merge(%{"props" => %{"status" => status}}, more))

  defp house(c, asleep) do
    put(
      c,
      [
        door("shut"),
        thing("house"),
        thing("ann", %{"props" => %{"asleep" => asleep}}),
        thing("bo", %{"props" => %{"asleep" => "no"}})
      ],
      [link("door", "part_of", "house"), link("ann", "about", "house"), link("bo", "about", "house")]
    )
  end

  defp tried(c, policy), do: with({:ok, said} <- Policy.try(c.ann["id"], c.board, policy), do: said)

  defp made(c, more) do
    name = "policy#{c.n}"
    {:ok, _} = Step.add(c.owner, Map.merge(%{"name" => name, "policy" => policy()}, more))
    on_exit(fn -> Step.remove(c.owner, name) end)
    {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", name, "write")
    Step.Runner.look()
    name
  end

  test "it tells when something becomes so, and not when it stays so", c do
    house(c, "yes")
    put(c, [door("open")])
    put(c, [door("open", %{"name" => "the door"})])
    said = tried(c, policy())
    assert %{"told" => 1, "messages" => [m]} = said
    assert m["data"] == %{"text" => "door in house is open, was shut: ann", "n" => 1}
    assert %{"specversion" => "1.0", "type" => "door.opened"} = m
  end

  test "what is around it counts: a value, none of them, a link that is no longer so", c do
    house(c, "no")
    put(c, [door("open")])
    assert %{"met" => 1, "told" => 0} = tried(c, policy())

    [house, sleeper] = policy()["where"]
    assert %{"told" => 1, "messages" => [m]} = tried(c, policy(%{"where" => [house, Map.put(sleeper, "none", true)]}))
    # what was not found is nothing
    assert m["data"]["text"] == "door in house is open, was shut: "

    put(c, [], [Map.put(link("door", "part_of", "house"), "valid_to", "2020-01-01T00:00:00Z")])
    assert %{"told" => 0} = tried(c, policy(%{"where" => [house]}))
  end

  test "of a link it knows both ends", c do
    house(c, "yes")
    on = [%{"all" => [%{"field" => "data.relation", "eq" => "part_of"}, %{"field" => "target.key", "eq" => "house"}]}]
    give = %{"type" => "joined", "data" => %{"text" => "{source.name} to {target.name}"}}
    said = tried(c, %{"on" => on, "give" => give})
    assert [%{"data" => %{"text" => "door to house"}}] = said["messages"]
  end

  test "what a thing says is not read as a template", c do
    put(c, [
      thing("house", %{"name" => "{sleeper.name}"}),
      thing("ann", %{"props" => %{"asleep" => "yes"}}),
      door("shut")
    ])

    put(c, [], [link("door", "part_of", "house"), link("ann", "about", "house")])
    put(c, [door("open")])

    assert %{"messages" => [%{"data" => %{"text" => "door in {sleeper.name} is open, was shut: ann"}}]} =
             tried(c, policy())
  end

  test "over the API it is tried, and a change says what was there before; once a thing is forgotten, so is that", c do
    house(c, "yes")
    put(c, [door("open")])
    body = JSON.encode!(%{"board" => "anns#{c.n}", "policy" => policy()})
    url = ~c"http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}/api/policies/try"
    headers = [{~c"authorization", ~c"Bearer #{c.ann["key"]}"}]

    {:ok, {{_, 200, _}, _, said}} =
      :httpc.request(:post, {url, headers, ~c"application/json", body}, [], body_format: :binary)

    assert %{"told" => 1} = JSON.decode!(said)

    was = fn ->
      {:ok, changes} = Changes.last(c.ann["id"])
      for x <- changes, x["board"] == c.board, x["was"], do: x["was"]
    end

    assert [%{"props" => %{"status" => "shut"}} = only] = was.()
    assert Map.keys(only) -- ~w(props) == []
    {:ok, _} = Graph.forget(c.ann["id"], "anns#{c.n}", %{"nodes" => [["Thing", "door"]]})
    assert was.() == []
  end

  test "nobody tries it on a board that they may not read", c do
    assert {:error, :not_found} = Policy.try(c.bob["id"], c.board, policy())
  end

  test "a URL is sent what comes after it was made, once, as a CloudEvent", c do
    house(c, "yes")
    put(c, [door("open")])
    test = self()

    url =
      serve(fn body, headers ->
        send(test, {:sent, body, headers})
        {200, nil}
      end)

    made(c, %{"runs" => url})
    put(c, [door("shut")])
    put(c, [door("open")])
    assert_receive {:sent, m, headers}, 15_000
    assert headers["content-type"] == "application/cloudevents+json"
    assert m["data"]["text"] == "door in house is open, was shut: ann"
    assert m["source"] == "graphboard/anns#{c.n}"
    refute_receive {:sent, _, _}, 1_500
  end

  test "on the board it is a message about the thing, which others follow", c do
    house(c, "yes")
    name = made(c, %{"runs" => "board"})
    put(c, [door("open")])

    found =
      wait_for(fn ->
        {:ok, rows} =
          DB.as(c.ann["id"], fn ->
            DB.all(
              "select m.name, m.origin, m.status, m.props, t.key as about from graphboard.node m join graphboard.edge e on e.source = m.id join graphboard.node t on t.id = e.target where m.type = 'Message' and m.board = $1::text::uuid",
              [c.board]
            )
          end)

        if rows != [], do: rows
      end)

    assert [
             %{
               "name" => "door in house is open, was shut: ann",
               "origin" => ^name,
               "status" => "confirmed",
               "about" => "door"
             } = m
           ] = found

    assert %{"message_type" => "door.opened", "n" => "1"} = m["props"]
  end

  test "it reads no more than its principal may", c do
    # bob's board has a thing that ann's policy has no right to
    {:ok, _} = Graph.add(c.bob["id"], c.bobs, %{"nodes" => [door("shut")]})
    name = made(c, %{"runs" => "board", "policy" => Map.delete(policy(), "where")})
    {:ok, _} = Graph.add(c.bob["id"], c.bobs, %{"nodes" => [door("open")]})
    house(c, "yes")
    put(c, [door("open")])
    wait_for(fn -> Enum.find(elem(Step.list(c.owner), 1), &(&1["name"] == name and &1["added"] > 0)) end)
    {:ok, rows} = DB.as(c.bob["id"], fn -> DB.all("select 1 from graphboard.node where type = 'Message'") end)
    assert rows == []
  end

  test "what is wrong is refused, with the reason", c do
    add = &Step.add(c.owner, Map.merge(%{"name" => "wrong#{c.n}", "runs" => "board", "policy" => policy()}, &1))
    where = &%{"policy" => policy(%{"where" => &1})}

    for {bad, why} <- [
          {%{"policy" => nil}, "only a policy"},
          {%{"runs" => "embedder"}, "what it runs"},
          {%{"policy" => %{}}, "a policy has"},
          {%{"policy" => policy(%{"on" => []})}, "`on` is"},
          {%{"policy" => policy(%{"on" => [%{"field" => "op", "matches" => "("}]})}, "`on` is"},
          {%{"policy" => policy(%{"give" => %{"type" => "x"}})}, "`give` has"},
          {where.([%{"as" => "a", "of" => "nobody", "link" => "about"}]), "nothing before it"},
          {where.([
             %{"as" => "a", "of" => "thing", "link" => "about", "none" => true},
             %{"as" => "b", "of" => "a", "link" => "about"}
           ]), "nothing before it"},
          {where.([%{"as" => "thing", "of" => "thing", "link" => "about"}]), "each of `where`"},
          {where.([%{"as" => "a", "of" => "thing", "link" => "about", "when" => %{}}]), "each of `where`"}
        ] do
      assert {:error, said} = add.(bad)
      assert said =~ why
    end

    assert {:error, :forbidden} =
             Step.add(c.ann["id"], %{"name" => "ann#{c.n}", "runs" => "board", "policy" => policy()})
  end

  test "a condition means what it means in a Cascade Skill" do
    input = %{"a" => %{"b" => 3, "t" => "Ärger"}, "none" => nil}

    for {c, met?} <- [
          {%{"field" => "a.b", "eq" => 3}, true},
          {%{"field" => "a.x", "ne" => 3}, false},
          {%{"field" => "a.x", "exists" => false}, true},
          {%{"field" => "none", "exists" => true}, true},
          {%{"field" => "a.b", "gt" => 2}, true},
          {%{"field" => "a.t", "gt" => 2}, false},
          {%{"field" => "a.b", "in" => [1, 3]}, true},
          {%{"field" => "a.t", "matches" => "^\\w+$"}, true},
          {%{"any" => [%{"field" => "a.b", "lt" => 1}, %{"not" => %{"field" => "a.b", "lt" => 1}}]}, true},
          {%{"all" => []}, true}
        ] do
      assert Condition.valid?(c)
      assert Condition.met?(input, c) == met?, inspect(c)
    end

    for bad <- [
          %{},
          %{"field" => "a"},
          %{"field" => "a", "like" => 1},
          %{"field" => "a", "eq" => 1, "ne" => 2},
          %{"field" => "a", "gt" => "1"}
        ],
        do: refute(Condition.valid?(bad))
  end
end

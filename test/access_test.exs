defmodule Graphboard.AccessTest do
  use Graphboard.Case, async: true
  alias Graphboard.Web.MCP.{Resources, Tools}

  setup %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [
          thing("secret#{n}", %{"props" => %{"labels" => ["alias#{n}"], "began" => "2020-01-01"}}),
          thing("other#{n}")
        ],
        "edges" => [link("secret#{n}", "about", "other#{n}")],
        "documents" => [%{"uri" => "u", "text" => "the secret#{n} word"}]
      })

    rule = %{"name" => "stops", "when" => %{"running" => "no"}, "then" => %{"works" => "no"}, "within" => 9}
    {:ok, _} = Graphboard.World.rule(ann["id"], b, rule)
    seen = %{"thing" => ["Thing", "secret#{n}"], "property" => "works", "value" => "as the secret#{n} does"}
    {:ok, _} = Graphboard.World.observe(ann["id"], b, [seen])

    said = %{
      "thing" => ["Thing", "secret#{n}"],
      "property" => "worth",
      "value" => "secret#{n}",
      "source" => ["Thing", "other#{n}"]
    }

    {:ok, _} = Graphboard.Belief.state(ann["id"], b, [said])
    due = %{"name" => "done", "of" => %{"type" => "Thing"}, "from" => "began", "days" => 1, "until" => "ended"}
    {:ok, _} = Graphboard.Expectation.set(ann["id"], b, due)
    {:ok, _} = Graphboard.Action.allow(ann["id"], b, "draft a follow-up")
    late = ["Discrepancy", "expected: done: Thing secret#{n}"]

    draft = %{
      "action" => "draft a follow-up",
      "thing" => late,
      "inputs" => %{"to" => "x", "text" => "y"},
      "propose" => true
    }

    {:ok, _} = Graphboard.Action.act(ann["id"], b, draft)
    %{id: id(ann, b, "secret#{n}")}
  end

  # what an agent with bob's key is told, by every tool, resource and event that reads
  defp told(bob, id, n) do
    tool = fn name, args -> Tools.call(bob["id"], name, args) end

    {:ok, events, _, _} =
      Resources.events(bob["id"], %{"id" => board_of(id), "name" => ""}, %{"mine" => true}, "0-0", 100)

    [
      tool.("recall", %{"question" => "secret word"}),
      tool.("about", %{"things" => [id], "hops" => 3}),
      tool.("changes", %{"since" => "2026-01-01", "limit" => 200}),
      Tools.instructions(bob["id"]) =~ "anns#{n}" && "secret#{n}",
      inspect(Resources.resources(bob["id"])) =~ "anns#{n}" && "secret#{n}",
      Resources.read(bob["id"], "graphboard://thing/#{id}"),
      Resources.read(bob["id"], "graphboard://board/anns#{n}"),
      events
    ]
  end

  defp board_of(id),
    do:
      DB.system("select board from graphboard.change where id = $1::text::uuid limit 1", [id])
      |> hd()
      |> Map.get("board")

  # the discrepancy that is about it
  defp late_of(id) do
    sql =
      "select data->>'source' as source from graphboard.change where what = 'edge' and data->>'target' = $1 and data->>'relation' = 'about' limit 1"

    [%{"source" => late}] = DB.system(sql, [id])
    late
  end

  # all that bob could learn through every interface that reads
  defp seen(bob, id, n) do
    {:ok, recall} = Graph.recall(bob["id"], "secret#{n} word")
    {:ok, near} = Graph.neighbours(bob["id"], [id], hops: 2)
    {:ok, far} = Graph.neighbours(bob["id"], [id], links: ["about"], way: "out")
    {:ok, called} = DB.as(bob["id"], fn -> Graphboard.Names.in_text("the alias#{n}") end)
    {:ok, words} = DB.as(bob["id"], fn -> DB.all("select text from graphboard.label") end)
    {:ok, kept} = Graphboard.Vocabulary.list(bob["id"])
    {:ok, observed} = DB.as(bob["id"], fn -> DB.all("select value from graphboard.observation") end)

    expected =
      case Graphboard.World.expect(bob["id"], board_of(id), id, "running", "no") do
        {:ok, what} -> what
        {:error, :not_found} -> nil
      end

    believed =
      with {:ok, what} <- Graphboard.Belief.of(bob["id"], board_of(id), id, "worth"), do: what, else: (_ -> nil)

    {:ok, sources} = Graphboard.Belief.sources(bob["id"], board_of(id))
    assert believed == nil == (sources == [])

    {:ok, standing} = Graphboard.Expectation.standing(bob["id"], board_of(id))

    {:ok, due} =
      DB.as(bob["id"], fn ->
        DB.all("select e.name, x.key from graphboard.expectation e, graphboard.expected(e.id, current_date) x")
      end)

    # each way alone, since any of the others would hide that it shows nothing
    assert inspect(standing, limit: :infinity) =~ "secret#{n}" == (due != [])

    {:ok, acts} = Graphboard.Action.acts(bob["id"])
    {:ok, open} = Graphboard.Action.for_thing(bob["id"], late_of(id))
    {:ok, on} = Graphboard.Action.list(bob["id"], board_of(id))
    assert inspect(acts, limit: :infinity) =~ "secret#{n}" == (due != [])
    assert Enum.any?(on, & &1["on"]) == (due != [])

    kept = inspect(kept) =~ "anns#{n}" && "secret#{n}"
    {:ok, view} = Graph.view(bob["id"], "about", %{"ids" => [id]})
    {:ok, changes} = Changes.since(bob["id"], nil, 5000)
    {:ok, last} = Changes.last(bob["id"], nil, 5000)
    news = Graphboard.News.lines(bob["id"], last)
    {:ok, picture} = Graph.picture(bob["id"], limit: 20_000)
    {:ok, things} = Graph.things(bob["id"], [id], [])
    {:ok, said} = Graph.said(bob["id"], id)

    {:ok, kinds} = Graph.link_kinds(bob["id"], ["anns#{n}"])
    assert kinds == [] == (believed == nil)

    # what the page of sources and the page beside a thing read
    {:ok, writers} = Graph.writers(bob["id"])
    assert inspect(writers, limit: :infinity) =~ board_of(id) == (believed != nil)

    {:ok, node} =
      DB.as(bob["id"], fn ->
        DB.one("select id, type, key, board from graphboard.node where id = $1::text::uuid", [id])
      end)

    known =
      Graphboard.Web.Known.read(
        bob["id"],
        node || %{"id" => id, "type" => "Thing", "key" => "secret#{n}", "board" => board_of(id)}
      )

    assert known != nil == (believed != nil)

    inspect(
      [
        recall,
        near,
        far,
        called,
        words,
        kept,
        expected,
        observed,
        believed,
        standing,
        due,
        acts,
        open != [] && "secret#{n}",
        view,
        changes["changes"],
        last,
        news,
        picture,
        things,
        known,
        said | told(bob, id, n)
      ],
      limit: :infinity,
      printable_limit: :infinity
    ) =~ "secret#{n}"
  end

  test "nobody sees another's board until they are let in, by any interface", %{ann: ann, bob: bob, n: n, id: id} do
    refute seen(bob, id, n)
    assert seen(ann, id, n)
    assert {:ok, :ok} = Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    assert seen(bob, id, n)
    assert {:ok, :ok} = Access.grant(ann["id"], "anns#{n}", bob["name"], nil)
    refute seen(bob, id, n)
  end

  test "who may read may not write, and who may write may not let others in", %{ann: ann, bob: bob, board: b, n: n} do
    add = fn -> Graph.add(bob["id"], b, %{"nodes" => [thing("bobs")]}) end
    assert {:error, :forbidden} = add.()
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    assert {:error, :forbidden} = add.()
    assert {:error, :forbidden} = Access.grant(bob["id"], "anns#{n}", bob["name"], "write")
    Access.grant(ann["id"], "anns#{n}", bob["name"], "write")
    assert {:ok, %{"nodes" => 1}} = add.()
    assert {:error, :forbidden} = Access.grant(bob["id"], "anns#{n}", bob["name"], "manage")
  end

  test "each thing that an agent is offered is told to those who may see it, and to nobody else", c do
    %{ann: ann, bob: bob, n: n, id: id} = c
    # until the transactions of other tests are over it counts as still to come
    {:ok, %{"changes" => [_ | _]}} = Changes.wait(ann["id"], nil, 100, 5_000)
    for {told, i} <- Enum.with_index(told(ann, id, n)), do: assert({i, inspect(told) =~ "secret#{n}"} == {i, true})
    for {told, i} <- Enum.with_index(told(bob, id, n)), do: assert({i, inspect(told) =~ "secret#{n}"} == {i, false})
    # nor can he write to it, or learn that it is there

    for tool <- ["remember", "forget"], board <- ["anns#{n}", "nope"] do
      things = if tool == "forget", do: ["Thing/secret#{n}"], else: [%{"kind" => "Thing", "key" => "x"}]
      {:error, why} = Tools.call(bob["id"], tool, %{"board" => board, "things" => things})
      assert why =~ "There is no board called #{board} that you can see."
    end

    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")

    for {tool, things} <- [{"remember", [%{"kind" => "Thing", "key" => "x"}]}, {"forget", ["Thing/secret#{n}"]}] do
      {:error, why} = Tools.call(bob["id"], tool, %{"board" => "anns#{n}", "things" => things})
      assert why =~ "not write to it. You may write to: bobs#{n}."
    end

    assert inspect(told(ann, id, n)) =~ "secret#{n}"
  end

  test "a reader cannot change or remove what is there", %{ann: ann, bob: bob, n: n, id: id, board: b} do
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    retired = Map.put(link("secret#{n}", "about", "other#{n}"), "status", "retired")
    assert {:error, :forbidden} = Graph.add(bob["id"], b, %{"edges" => [retired]})

    for sql <- [
          "update graphboard.node set name = 'x' where id = $1::text::uuid returning id",
          "delete from graphboard.node where id = $1::text::uuid returning id"
        ] do
      assert match?({:ok, []}, DB.as(bob["id"], fn -> DB.all(sql, [id]) end)) or
               match?({:error, :forbidden}, DB.as(bob["id"], fn -> DB.all(sql, [id]) end))
    end

    assert id(ann, b, "secret#{n}") == id
  end

  test "a link to another's thing needs sight of it, and shows it to nobody else", %{
    ann: ann,
    bob: bob,
    bobs: bobs,
    n: n,
    id: id
  } do
    link = %{
      "nodes" => [thing("mine")],
      "edges" => [%{"source" => ["Thing", "mine"], "relation" => "about", "target" => id}]
    }

    assert {:error, _} = Graph.add(bob["id"], bobs, link)
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    assert {:ok, %{"edges" => 1}} = Graph.add(bob["id"], bobs, link)
    # ann does not see that bob has linked to hers
    {:ok, %{"nodes" => nodes}} = Graph.neighbours(ann["id"], [id])
    refute Enum.any?(nodes, &(&1["name"] == "mine"))
    Access.grant(ann["id"], "anns#{n}", bob["name"], nil)
    {:ok, near} = Graph.neighbours(bob["id"], [id(bob, bobs, "mine")])
    refute inspect(near) =~ "secret#{n}"
  end

  test "who asks for public boards is given nothing of the others, by any way to read that takes it", c do
    %{ann: ann, n: n, id: id} = c

    told = fn words ->
      {:ok, recall} = Graph.recall(ann["id"], "secret#{n} word", visibility: words)
      {:ok, both} = Graph.recall(ann["id"], "secret#{n} word", visibility: words, boards: ["anns#{n}"])
      {:ok, view} = Graph.view(ann["id"], "about", %{"ids" => [id], "visibility" => words})
      {:ok, named} = Graph.view(ann["id"], "about", %{"text" => "secret#{n}", "visibility" => words})
      {:ok, picture} = Graph.picture(ann["id"], limit: 20_000, visibility: words)

      for part <- [recall, both, view, named, picture],
          do: inspect(part, limit: :infinity, printable_limit: :infinity) =~ "secret#{n}"
    end

    assert told.(["public"]) == List.duplicate(false, 5)
    assert told.([]) == List.duplicate(false, 5)
    assert told.(["private"]) == List.duplicate(true, 5)
    assert {:ok, :ok} = Access.visible(ann["id"], "anns#{n}", " Public ")
    assert told.(["public"]) == List.duplicate(true, 5)
    assert told.(["private"]) == List.duplicate(false, 5)
    # another board does not open what is on this one
    {:ok, %{"passages" => []}} = Graph.recall(ann["id"], "secret#{n}", visibility: ["public"], boards: ["bobs#{n}"])
  end

  test "for whom a board is, only its owner or an admin says, and never an agent", c do
    %{owner: owner, ann: ann, bob: bob, n: n} = c
    word = fn -> Enum.find(Access.boards(owner), &(&1["name"] == "anns#{n}"))["visibility"] end
    assert word.() == "private"
    assert {:error, :not_found} = Access.visible(bob["id"], "anns#{n}", "public")
    Access.grant(ann["id"], "anns#{n}", bob["name"], "manage")
    assert {:error, :forbidden} = Access.visible(bob["id"], "anns#{n}", "public")

    for bad <- ["", " ", "a\nb", "<b>", String.duplicate("a", 41)],
        do: assert({:error, _} = Access.visible(ann["id"], "anns#{n}", bad))

    assert word.() == "private"
    assert {:ok, :ok} = Access.visible(owner, "anns#{n}", "team 2")
    assert word.() == "team 2"

    {:ok, bot} = Access.principal(owner, "bot#{n}", "agent")
    {:ok, _} = Access.board(bot["id"], "bots#{n}")
    assert {:error, :forbidden} = Access.visible(bot["id"], "bots#{n}", "public")
    # nor by writing to the table itself
    sql = "insert into graphboard.board (name, owner, visibility) values ($1, graphboard.me(), 'public') returning id"
    assert {:error, :forbidden} = DB.as(bot["id"], fn -> DB.all(sql, ["more#{n}"]) end)
  end

  test "a role passes its access on to its members", %{owner: owner, ann: ann, bob: bob, n: n, id: id} do
    {:ok, role} = Access.principal(owner, "team#{n}", "role")
    assert role["key"] == nil
    Access.grant(owner, "anns#{n}", "team#{n}", "read")
    refute seen(bob, id, n)
    assert {:ok, :ok} = Access.join(owner, bob["id"], role["id"])
    assert seen(bob, id, n)
    assert {:error, :forbidden} = Access.join(ann["id"], ann["id"], role["id"])
  end

  test "only an admin makes principals, and nobody can make themselves one", %{ann: ann} do
    assert {:error, :forbidden} = Access.principal(ann["id"], "eve")

    r =
      DB.as(ann["id"], fn ->
        DB.all("update graphboard.principal set admin = true where id = $1::text::uuid returning admin", [ann["id"]])
      end)

    assert r in [{:ok, []}, {:error, :forbidden}]
    refute Access.me(ann["id"])["admin"]
    # nor read the keys of others
    assert {:error, :forbidden} = DB.as(ann["id"], fn -> DB.all("select key_hash from graphboard.principal") end)
  end
end

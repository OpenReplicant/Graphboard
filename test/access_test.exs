defmodule Graphboard.AccessTest do
  use Graphboard.Case, async: true

  setup %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("secret#{n}"), thing("other#{n}")],
        "edges" => [link("secret#{n}", "about", "other#{n}")],
        "documents" => [%{"uri" => "u", "text" => "the secret#{n} word"}]
      })

    %{id: id(ann, b, "secret#{n}")}
  end

  # all that bob could learn through every interface that reads
  defp seen(bob, id, n) do
    {:ok, recall} = Graph.recall(bob["id"], "secret#{n} word")
    {:ok, near} = Graph.neighbours(bob["id"], [id], hops: 2)
    {:ok, view} = Graph.view(bob["id"], "about", %{"ids" => [id]})
    {:ok, changes} = Changes.since(bob["id"], nil, 5000)
    {:ok, last} = Changes.last(bob["id"], nil, 5000)
    news = Graphboard.News.lines(bob["id"], last)
    {:ok, picture} = Graph.picture(bob["id"], limit: 20_000)
    {:ok, things} = Graph.things(bob["id"], [id], [])
    {:ok, said} = Graph.said(bob["id"], id)

    inspect([recall, near, view, changes["changes"], last, news, picture, things, said],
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

  test "a reader cannot change or remove what is there", %{ann: ann, bob: bob, n: n, id: id, board: b} do
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")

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

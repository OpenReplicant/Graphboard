defmodule Graphboard.RestoreTest do
  # not beside the others: for a moment nobody can build the index
  use Graphboard.Case, async: false

  test "after a restore, which gives the tables new numbers, the index is registered again", %{ann: ann, board: b} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{"nodes" => [thing("p"), thing("q")], "edges" => [link("p", "depends_on", "q")]})

    uri = URI.parse(System.fetch_env!("GRAPHBOARD_DATABASE_URL"))
    [user, password] = String.split(uri.userinfo, ":")

    {:ok, admin} =
      Postgrex.start_link(
        hostname: uri.host,
        port: uri.port,
        username: user,
        password: password,
        database: Path.basename(uri.path),
        pool_size: 1
      )

    register = fn -> Postgrex.query!(admin, "select graphboard.index_registered()", []).rows end

    # as at a start: the server makes no index just now
    :sys.suspend(Graphboard.Index)
    assert register.() == [[false]]
    Postgrex.query!(admin, "update graph._registered_tables set table_oid = 1", [])
    assert register.() == [[true]]
    :sys.resume(Graphboard.Index)
    assert %{"nodes" => _} = Graphboard.Index.make()
    q = "MATCH (a:node)-[r:depends_on]->(b:node) WHERE a.id = $id RETURN b.name AS name"
    assert {:ok, [%{"name" => "q"}]} = Graph.gql(ann["id"], q, %{"id" => id(ann, b, "p")})
  end
end

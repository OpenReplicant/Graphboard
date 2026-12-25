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
    # a table can get the number it had before by chance, while the other does not
    for column <- ["from_table_oid", "to_table_oid"] do
      Postgrex.query!(admin, "update graph._registered_edges set #{column} = 1", [])
      assert register.() == [[true]]
    end

    assert register.() == [[false]]
    :sys.resume(Graphboard.Index)
    assert %{"nodes" => _} = Graphboard.Index.make()
    q = "MATCH (a:node)-[r:depends_on]->(b:node) WHERE a.id = $id RETURN b.name AS name"
    assert {:ok, [%{"name" => "q"}]} = Graph.gql(ann["id"], q, %{"id" => id(ann, b, "p")})
  end

  test "in a new server, whose transactions begin low again, the changes keep their order and the steps their place",
       %{ann: ann, board: b, n: n} do
    for key <- ["one", "two", "three"], do: {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing(key)]})
    db = superuser()
    all = fn sql -> Postgrex.query!(db, sql, []).rows end
    assert all.("select graphboard.changes_renumbered()") == [[false]]
    order = "select id::text, op from graphboard.change order by tx, seq"

    unread =
      "select count(*) from graphboard.change c, graphboard.step_at a where a.step = 's#{n}' and (c.tx, c.seq) > (a.tx, a.seq)"

    all.("begin")
    before = all.(order)

    all.("""
    with p as (insert into graphboard.principal (name, kind) values ('s#{n}', 'agent') returning id)
    insert into graphboard.step (name, principal, runs, active) select 's#{n}', id, 'http://127.0.0.1:1', false from p
    """)

    # it has read all but the last two
    all.(
      "insert into graphboard.step_at (step, board, tx, seq) select 's#{n}', '#{b}', tx, seq from graphboard.change order by change.tx desc, seq desc offset 2 limit 1"
    )

    all.("update graphboard.change set tx = (tx::text::bigint + 1000000000000)::text::xid8")
    all.("update graphboard.step_at set tx = (tx::text::bigint + 1000000000000)::text::xid8 where step = 's#{n}'")
    assert all.("select graphboard.changes_renumbered()") == [[true]]
    assert all.(order) == before
    assert all.(unread) == [[2]]
    assert [[true]] = all.("select bool_and(tx < pg_snapshot_xmin(pg_current_snapshot())) from graphboard.change")
    assert all.("select graphboard.changes_renumbered()") == [[false]]
    all.("rollback")
  end
end

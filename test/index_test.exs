defmodule Graphboard.IndexTest do
  # not beside the others: pgGraph keeps for some minutes each index file that a connection has read
  use Graphboard.Case, async: false

  # how many index files there are, as the superuser of the test's database, who may look
  defp files do
    uri = URI.parse(System.fetch_env!("GRAPHBOARD_DATABASE_URL"))
    [user, password] = String.split(uri.userinfo, ":")

    {:ok, pid} =
      Postgrex.start_link(hostname: uri.host, port: uri.port, username: user, password: password, database: "postgres")

    %{rows: rows} =
      Postgrex.query!(
        pid,
        "select f from pg_ls_dir('graph', true, false) d, pg_ls_dir('graph/' || d) e, pg_ls_dir('graph/' || d || '/' || e) f where f like '%base.pggraph'",
        []
      )

    GenServer.stop(pid)
    length(rows)
  end

  test "changing one thing again and again does not fill the disk with indexes", %{ann: ann, board: b} do
    before = files()

    for i <- 1..30 do
      {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("same", %{"name" => "same #{i}"})]})
      assert %{"nodes" => _} = Graphboard.Index.make()
    end

    # pgGraph keeps two
    assert files() - before < 10
  end
end

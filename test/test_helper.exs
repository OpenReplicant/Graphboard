ExUnit.start()

defmodule Graphboard.Answers do
  @moduledoc false
  @behaviour Plug
  import Plug.Conn
  def init(answer), do: answer

  # a question in the address, as MediaWiki's API has it
  def call(%{method: "GET", request_path: "/w/api.php"} = conn, answer) do
    {status, what} = answer.(fetch_query_params(conn).query_params, Map.new(conn.req_headers))
    conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(what))
  end

  # it is well
  def call(%{method: "GET"} = conn, _answer), do: send_resp(conn, 200, "{}")

  def call(conn, answer) do
    {:ok, body, conn} = read_body(conn, length: 20_000_000)
    {status, what} = answer.(JSON.decode!(body), Map.new(conn.req_headers))
    conn |> put_resp_content_type("application/json") |> send_resp(status, if(what, do: JSON.encode!(what), else: ""))
  end
end

defmodule Graphboard.Case do
  @moduledoc "Tests run against the database that `test.sh` starts, each with people and boards of its own, so all at once."
  use ExUnit.CaseTemplate
  alias Graphboard.{Access, DB}

  using do
    quote do
      import Graphboard.Case
      alias Graphboard.{Access, Changes, DB, Graph}
    end
  end

  setup do
    owner = Access.whose(System.fetch_env!("GRAPHBOARD_OWNER_KEY"))
    n = System.unique_integer([:positive])
    {:ok, ann} = Access.principal(owner, "ann#{n}", "person")
    {:ok, bob} = Access.principal(owner, "bob#{n}", "person")
    {:ok, board} = Access.board(ann["id"], "anns#{n}")
    {:ok, bobs} = Access.board(bob["id"], "bobs#{n}")
    %{owner: owner, ann: ann, bob: bob, board: board, bobs: bobs, n: n}
  end

  def thing(key, more \\ %{}), do: Map.merge(%{"type" => "Thing", "key" => key, "name" => key}, more)
  def link(a, relation, b), do: %{"source" => ["Thing", a], "relation" => relation, "target" => ["Thing", b]}

  @doc "Reads a source into the test's server, as `bin/graphboard-load` does; what it said. `main` takes the key and the board from the environment, which other tests share."
  def load(key, board, args) do
    url = "http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}"
    elixir = System.find_executable("elixir")
    paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])
    call = ~s|Graphboard.Load.main(System.argv())|
    env = [{"GRAPHBOARD_KEY", key}, {"GRAPHBOARD_BOARD", board}]

    {said, status} =
      System.cmd(elixir, paths ++ ["-e", call, "--", url | args], env: env, stderr_to_stdout: true)

    assert status == 0, said
    said
  end

  @doc "A small HTTP server for this test: `answer` is given each request's JSON (or the query of a GET to `/w/api.php`) and its headers, and returns `{status, what to send as JSON}`. Its URL."
  def serve(answer) do
    server = start_supervised!({Bandit, plug: {Graphboard.Answers, answer}, ip: :loopback, port: 0, startup_log: false})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  @doc "A connection as the login of `GRAPHBOARD_DATABASE_URL`, for what neither the server nor a principal may do."
  def superuser do
    %{host: host, port: port, userinfo: who, path: "/" <> database} =
      URI.parse(System.fetch_env!("GRAPHBOARD_DATABASE_URL"))

    [user, password] = String.split(who, ":")

    start_supervised!(
      {Postgrex,
       hostname: host,
       port: port,
       username: user,
       password: password,
       database: database,
       pool_size: 1,
       types: Graphboard.DB.Types}
    )
  end

  @doc "Waits until `fun` gives something, and returns it."
  def wait_for(fun, tries \\ 200) do
    case fun.() do
      x when x in [nil, false] and tries > 0 -> Process.sleep(50) && wait_for(fun, tries - 1)
      x when x in [nil, false] -> flunk("it did not come")
      x -> x
    end
  end

  @doc "A browser that `who` signed in with, by their key."
  def browser(who) do
    import Phoenix.ConnTest

    conn =
      dispatch(build_conn(), Graphboard.Web.Endpoint, :post, "/sign-in", %{name: who["name"], password: who["key"]})

    302 = conn.status
    conn
  end

  def id(who, board, key) do
    {:ok, row} =
      DB.as(who["id"], fn ->
        DB.one("select id from graphboard.node where board = $1::text::uuid and key = $2", [board, key])
      end)

    row && row["id"]
  end
end

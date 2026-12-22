defmodule Graphboard.WebTest do
  use Graphboard.Case, async: true
  import Phoenix.ConnTest
  import Plug.Conn
  import Phoenix.LiveViewTest
  @endpoint Graphboard.Web.Endpoint

  defp call(who, method, path, body \\ nil) do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer " <> who["key"])
      |> dispatch(@endpoint, method, path, body && JSON.encode!(body))

    {conn.status, JSON.decode!(conn.resp_body)}
  end

  test "without a key there is nothing but a sign of life" do
    assert build_conn() |> get("/health") |> response(200) == "ok"
    for path <- ["/", "/api/graph", "/api/changes"], do: assert(build_conn() |> get(path) |> response(401))
    assert build_conn() |> put_req_header("authorization", "Bearer gb_wrong") |> get("/api/me") |> response(401)
  end

  test "another site's page cannot write with a browser's saved key", %{ann: ann} do
    conn =
      build_conn()
      |> put_req_header("authorization", Plug.BasicAuth.encode_basic_auth("x", ann["key"]))
      |> put_req_header("content-type", "application/json")

    assert conn |> put_req_header("sec-fetch-site", "cross-site") |> post("/api/add", "{}") |> response(401)
    assert conn |> put_req_header("sec-fetch-site", "same-origin") |> post("/api/add", "{}") |> response(400)
  end

  test "add, recall, walk, view and follow, over HTTP", %{ann: ann, bob: bob, n: n} do
    assert {200, %{"nodes" => 2, "edges" => 1}} =
             call(ann, :post, "/api/add", %{
               "board" => "new#{n}",
               "origin" => "t",
               "nodes" => [thing("gear#{n}"), thing("cog#{n}")],
               "edges" => [link("gear#{n}", "about", "cog#{n}")],
               "documents" => [%{"uri" => "u", "text" => "A gear#{n} turns."}]
             })

    assert {200, %{"named" => [%{"id" => id}], "passages" => [%{"text" => "A gear" <> _}]}} =
             call(ann, :post, "/api/recall", %{"query" => "gear#{n}"})

    assert {200, %{"named" => [%{"id" => ^id}]}} = call(ann, :post, "/api/named", %{"text" => "the gear#{n}."})
    assert {200, %{"nodes" => [_, _]}} = call(ann, :post, "/api/neighbours", %{"ids" => [id]})
    assert {200, %{"text" => "**gear" <> _}} = call(ann, :post, "/api/view", %{"ids" => [id]})
    assert {200, %{"nodes" => [_, _], "edges" => [_]}} = call(ann, :get, "/api/graph?boards=new#{n}")
    assert {200, %{"changes" => [_ | _], "cursor" => at}} = call(ann, :get, "/api/changes?limit=5000&wait=5")
    # waiting for something new
    waiting = Task.async(fn -> call(ann, :get, "/api/changes?after=#{at}&wait=5") end)
    Process.sleep(150)
    call(ann, :post, "/api/add", %{"board" => "new#{n}", "nodes" => [thing("late#{n}")]})
    assert {200, %{"changes" => [%{"data" => %{"name" => "late" <> _}} | _]}} = Task.await(waiting, 10_000)
    assert {403, _} = call(bob, :post, "/api/principals", %{"name" => "x#{n}"})

    assert {404, _} =
             call(bob, :post, "/api/access", %{"board" => "new#{n}", "principal" => bob["name"], "level" => "manage"})

    assert {400, %{"error" => "not a cursor"}} = call(ann, :get, "/api/changes?after=zzz")
    assert {200, [%{"name" => "anns" <> _}, %{"name" => "new" <> _}]} = call(ann, :get, "/api/boards")
  end

  test "an admin adds a step, turns it off, starts it again and removes it, over HTTP", %{ann: ann, n: n} do
    owner = %{"key" => System.fetch_env!("GRAPHBOARD_OWNER_KEY")}
    name = "web#{n}"
    test = self()
    url = serve(fn body, _ -> send(test, body) && {200, %{"nodes" => [thing("found")]}} end)
    new = %{"name" => name, "runs" => url, "wants" => %{"type" => ["Thing"]}}
    assert {403, _} = call(ann, :post, "/api/steps", new)
    assert {200, %{"name" => ^name, "active" => true}} = call(owner, :post, "/api/steps", new)
    on_exit(fn -> call(owner, :delete, "/api/steps/#{name}") end)
    assert {400, _} = call(owner, :post, "/api/steps", Map.put(new, "runs", "nowhere"))
    call(ann, :post, "/api/add", %{"board" => "anns#{n}", "nodes" => [thing("a")]})
    call(ann, :post, "/api/access", %{"board" => "anns#{n}", "principal" => name, "level" => "write"})
    assert_receive %{"changes" => [%{"data" => %{"key" => "a"}}]}, 10_000

    row = fn ->
      {200, steps} = call(owner, :get, "/api/steps")
      Enum.find(steps, &(&1["name"] == name))
    end

    assert soon(fn -> if row.()["added"] == 1, do: true end)
    assert {200, []} = call(ann, :get, "/api/steps")
    assert {200, %{"active" => false}} = call(owner, :post, "/api/steps/#{name}", %{"active" => false})
    assert {200, _} = call(owner, :post, "/api/steps/#{name}/again")
    assert %{"active" => false, "read" => [%{"level" => "write", "unread" => 2}]} = row.()
    assert {200, _} = call(owner, :post, "/api/steps/#{name}", %{"active" => true})
    assert_receive %{"changes" => [%{"data" => %{"key" => "a"}}]}, 10_000
    assert {200, _} = call(owner, :delete, "/api/steps/#{name}")
    assert {404, _} = call(owner, :delete, "/api/steps/#{name}")
  end

  test "the page finds, opens and is told what changes", %{ann: ann, bob: bob, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("oak#{n}", %{"props" => %{"title" => "<b>tall</b>"}}), thing("elm#{n}")],
        "edges" => [link("oak#{n}", "depends_on", "elm#{n}")],
        "documents" => [%{"uri" => "https://x/1", "title" => "Trees", "text" => "The oak#{n} is old."}]
      })

    open = fn who ->
      build_conn()
      |> put_req_header("authorization", Plug.BasicAuth.encode_basic_auth("x", who["key"]))
      |> get("/")
      |> live()
    end

    {:ok, page, _} = open.(ann)
    html = page |> element("form") |> render_change(%{"query" => "oak#{n}"})
    assert html =~ "The oak#{n} is old."
    oak = id(ann, b, "oak#{n}")
    assert_push_event page, "light", %{ids: [^oak]}
    html = render_click(page, "open", %{"id" => oak})
    assert html =~ "&lt;b&gt;tall" and html =~ "depends on" and html =~ "elm#{n}"
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("ash#{n}")]})
    assert Enum.any?(1..40, fn _ -> render(page) =~ "ash#{n}" || (Process.sleep(50) && false) end)
    assert_push_event page, "changed", %{"nodes" => [_ | _]}
    # bob's page has none of it
    {:ok, page, _} = open.(bob)
    refute render_click(page, "open", %{"id" => oak}) =~ "oak#{n}"
    refute page |> element("form") |> render_change(%{"query" => "oak#{n}"}) =~ "is old"
  end
end

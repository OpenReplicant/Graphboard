defmodule Graphboard.SignInTest do
  use Graphboard.Case, async: true
  import Phoenix.ConnTest
  import Plug.Conn
  import Phoenix.LiveViewTest
  alias Graphboard.SignIn
  @endpoint Graphboard.Web.Endpoint
  @password "a long enough one"

  defp hash(conn), do: conn |> token() |> SignIn.hash()
  defp token(conn), do: conn.resp_cookies["graphboard"].value

  # with a password too
  defp ready(who) do
    conn = browser(who)
    :ok = SignIn.set_password(hash(conn), who["key"], @password)
    conn
  end

  # as the superuser of the test's database, for what no other may do
  defp root(sql, params) do
    uri = URI.parse(System.fetch_env!("GRAPHBOARD_DATABASE_URL"))

    {:ok, pid} =
      Postgrex.start_link(
        hostname: uri.host,
        port: uri.port,
        username: "postgres",
        password: "test",
        database: "postgres"
      )

    Postgrex.query!(pid, sql, params)
    GenServer.stop(pid)
  end

  describe "the server's own login" do
    setup %{ann: ann, board: b, n: n} do
      {:ok, _} =
        Graph.add(ann["id"], b, %{
          "nodes" => [thing("x"), thing("y")],
          "edges" => [link("x", "about", "y")],
          "documents" => [%{"uri" => "u#{n}", "text" => "the x"}]
        })

      ready(ann)
      :ok
    end

    @tables ~w(node edge document passage mention board access principal member term password failed session expectation observation act board_action statement trust verdict belief_rule)

    test "reads no board, key, password or session by itself", %{ann: ann} do
      assert [%{"session_user" => "graphboard_server", "current_user" => "graphboard_server"}] =
               DB.system("select session_user::text, current_user::text")

      # by itself, and when it puts off the role it took for ann
      ways = [
        fn sql -> DB.system(sql) end,
        fn sql ->
          DB.as(ann["id"], fn ->
            DB.all("reset role")
            DB.all(sql)
          end)
        end
      ]

      for table <- @tables, way <- ways do
        rows =
          try do
            way.("select t::text from graphboard.#{table} t")
          rescue
            e in Postgrex.Error -> {:error, e.postgres.code}
          end

        assert rows in [[], {:ok, []}, {:error, :insufficient_privilege}, {:error, :forbidden}], "#{table} can be read"
      end

      # there was something to see
      assert {:ok, [_ | _]} = DB.as(ann["id"], fn -> DB.all("select id from graphboard.node") end)
    end

    test "changes nothing and is no superuser" do
      for sql <- [
            "delete from graphboard.node",
            "insert into graphboard.principal (name, admin) values ('eve', true)",
            "delete from graphboard.change",
            "select rolpassword from pg_authid",
            "set role postgres"
          ] do
        assert %{postgres: %{code: :insufficient_privilege}} = catch_error(DB.system(sql))
      end
    end

    test "whoever it becomes may not read the whole change log or call what is for signing in", %{bob: bob, ann: ann} do
      as_bob = fn sql, params -> DB.as(bob["id"], fn -> DB.all(sql, params) end) end
      {:ok, rows} = as_bob.("select distinct by from graphboard.change", [])
      refute ann["id"] in Enum.map(rows, & &1["by"])
      hash = SignIn.hash("x")
      assert {:error, :forbidden} = as_bob.("select graphboard.sign_in('x', 'y')", [])
      assert {:error, :forbidden} = as_bob.("select graphboard.signed_in($1)", [hash])
      assert {:error, :forbidden} = as_bob.("select graphboard.sign_out($1)", [hash])
      assert {:error, :forbidden} = as_bob.("select graphboard.whose($1)", [hash])
      assert {:error, :forbidden} = as_bob.("select graphboard.set_password($1, 'x', 'y')", [hash])
      assert {:error, :forbidden} = as_bob.("select graphboard.check_secret('x', 'y')", [])
      assert {:error, :forbidden} = as_bob.("select hash from graphboard.session", [])
      assert {:error, :forbidden} = as_bob.("select * from graphboard.password", [])

      assert %{postgres: %{code: :insufficient_privilege}} =
               catch_error(DB.system("select graphboard.check_secret('x', 'y')"))
    end
  end

  test "a name with its key or its password, and nothing else", %{ann: ann, bob: bob, n: n} do
    ready(ann)
    assert {:ok, _} = SignIn.sign_in(ann["name"], @password)
    assert {:ok, _} = SignIn.sign_in(ann["name"], ann["key"])

    for {name, secret} <- [
          {ann["name"], "a long enough on"},
          {ann["name"], ""},
          {ann["name"], bob["key"]},
          {ann["name"], nil},
          {ann["name"], <<0>>},
          {bob["name"], @password},
          {"nobody#{n}", @password}
        ],
        do: assert({:error, :wrong} = SignIn.sign_in(name, secret))
  end

  test "a role has nothing to sign in with", %{owner: owner, n: n} do
    {:ok, _} = Access.principal(owner, "crew#{n}", "role")
    for secret <- ["", nil, "null"], do: assert({:error, :wrong} = SignIn.sign_in("crew#{n}", secret))
  end

  test "a name that nobody has takes as long as a wrong password", %{ann: ann, n: n} do
    ready(ann)
    time = fn name -> Enum.min(for _ <- 1..3, do: elem(:timer.tc(fn -> SignIn.sign_in(name, "wrong") end), 0)) end
    # bcrypt takes tens of milliseconds, and all the rest one or two
    assert time.("nobody#{n}") > time.(ann["name"]) / 4
  end

  test "after five failures the password waits, also when they come at once; the key does not", %{
    ann: ann,
    bob: bob,
    n: n
  } do
    ready(ann)

    for name <- [ann["name"], "nobody#{n}"] do
      why =
        1..12
        |> Task.async_stream(fn _ -> SignIn.sign_in(name, "wrong") end, max_concurrency: 6, timeout: 30_000)
        |> Enum.map(fn {:ok, {:error, why}} -> why end)

      assert %{wrong: 5, wait: 7} = Enum.frequencies(why)
    end

    assert {:error, :wait} = SignIn.sign_in(ann["name"], @password)
    assert {:ok, _} = SignIn.sign_in(ann["name"], ann["key"])
    assert {:error, :wrong} = SignIn.sign_in(bob["name"], "wrong")
    # and after a quarter of an hour
    root("update graphboard.failed set since = since - interval '16 minutes' where name = $1", [
      SignIn.hash(ann["name"])
    ])

    assert {:ok, _} = SignIn.sign_in(ann["name"], @password)
  end

  test "the page: a form, an honest answer, and back to where one was going", %{ann: ann} do
    conn = get(build_conn(), "/people")
    assert redirected_to(conn) == "/sign-in?to=%2Fpeople"
    assert build_conn() |> get("/sign-in?to=%2Fpeople") |> html_response(200) =~ ~s(value="/people")
    form = %{"name" => ann["name"], "password" => "no", "to" => "/people"}
    conn = post(build_conn(), "/sign-in", form)
    assert html_response(conn, 401) =~ "do not go together"
    refute conn.resp_body =~ ~s(value="no")
    assert conn.resp_cookies == %{}
    conn = post(build_conn(), "/sign-in", %{form | "password" => ann["key"]})
    assert redirected_to(conn) == "/people"
    assert %{http_only: true, same_site: "Strict", secure: false} = conn.resp_cookies["graphboard"]
    assert conn |> get("/people") |> html_response(200) =~ ann["name"]

    for to <- ["https://x.example", "//x.example", "/\\x.example", "/\t/x.example", "x", "/sign-in", "", %{"a" => "b"}] do
      conn = post(build_conn(), "/sign-in", %{form | "password" => ann["key"], "to" => to})
      assert redirected_to(conn) == "/"
    end

    over_https = build_conn() |> put_req_header("x-forwarded-proto", "https")
    assert %{secure: true} = post(over_https, "/sign-in", %{form | "password" => ann["key"]}).resp_cookies["graphboard"]
    for _ <- 1..5, do: post(build_conn(), "/sign-in", form)
    assert build_conn() |> post("/sign-in", form) |> html_response(429) =~ "Too many"
  end

  test "the session opens the page and the API, as whoever it is of", %{ann: ann, bob: bob} do
    for who <- [ann, bob] do
      conn = browser(who)
      assert conn |> get("/api/me") |> json_response(200) |> Map.get("name") == who["name"]
      assert conn |> get("/") |> html_response(200) =~ who["name"]
      # not a token that anybody can read on the page
      refute get(conn, "/people").resp_body =~ token(conn)
    end

    # HTTP Basic is no way in any more, and a wrong key is not made good by a session
    basic = Plug.BasicAuth.encode_basic_auth(ann["name"], ann["key"])
    assert build_conn() |> put_req_header("authorization", basic) |> get("/api/me") |> response(401)

    assert ann
           |> browser()
           |> recycle()
           |> put_req_header("authorization", "Bearer x")
           |> get("/api/me")
           |> response(401)
  end

  test "a proxy that sends somebody's key with a page signs them in, once, and signing out holds until the page is asked for again",
       c do
    %{ann: ann, bob: bob} = c
    by = fn conn, key -> put_req_header(conn, "authorization", "Bearer " <> key) end
    first = build_conn() |> by.(ann["key"]) |> get("/people?x=1")
    assert redirected_to(first) == "/people?x=1"
    assert %{http_only: true, same_site: "Strict"} = first.resp_cookies["graphboard"]
    # with the session, whatever key comes along opens no other
    again = first |> recycle() |> by.(bob["key"]) |> get("/people?x=1")
    assert html_response(again, 200) =~ ann["name"]
    refute again.resp_cookies["graphboard"]
    {:ok, _, html} = first |> recycle() |> get("/") |> live()
    assert html =~ ann["name"]

    for wrong <- ["x", ""] do
      conn = build_conn() |> by.(wrong) |> get("/people")
      assert redirected_to(conn) == "/sign-in?to=%2Fpeople"
      refute conn.resp_cookies["graphboard"]
    end

    out = first |> recycle() |> by.(ann["key"]) |> post("/sign-out")
    form = out |> recycle() |> by.(ann["key"]) |> get(redirected_to(out))
    assert html_response(form, 200) =~ "Password or key"
  end

  test "another site's page, or another port's, writes nothing with the session", %{ann: ann, n: n} do
    write = fn headers ->
      headers
      |> Enum.reduce(ann |> browser() |> recycle(), fn {k, v}, c -> put_req_header(c, k, v) end)
      |> put_req_header("content-type", "application/json")
      |> post("/api/add", JSON.encode!(%{"board" => "w#{n}"}))
      |> Map.get(:status)
    end

    assert write.([{"sec-fetch-site", "cross-site"}]) == 403
    assert write.([{"sec-fetch-site", "same-site"}, {"origin", "http://www.example.com"}]) == 403
    assert write.([{"origin", "http://www.example.com:81"}]) == 403
    assert write.([{"origin", "null"}]) == 403
    refute Enum.any?(Access.boards(ann["id"]), &(&1["name"] == "w#{n}"))
    assert write.([{"sec-fetch-site", "same-origin"}]) == 200
    assert write.([{"origin", "http://www.example.com"}]) == 200

    conn = browser(ann)

    for path <- ["/sign-in", "/sign-out"],
        do:
          assert(
            conn
            |> recycle()
            |> put_req_header("sec-fetch-site", "cross-site")
            |> post(path, %{})
            |> response(403)
          )

    assert conn |> get("/api/me") |> response(200)
  end

  test "signing out ends the session and the pages that are open with it, and no others", %{ann: ann, bob: bob} do
    conn = browser(ann)
    {:ok, page, _} = conn |> get("/") |> live()
    {:ok, people, _} = conn |> get("/people") |> live()
    others = for who <- [ann, bob], do: elem(who |> browser() |> get("/") |> live(), 1)
    out = post(conn, "/sign-out")
    assert redirected_to(out) == "/sign-in"
    assert %{max_age: 0} = out.resp_cookies["graphboard"]
    for p <- [page, people], do: assert_redirect(p, "/sign-in", 2000)
    # the same cookie, kept by somebody
    assert conn |> get("/api/me") |> response(401)
    assert conn |> get("/") |> redirected_to() == "/sign-in?to=%2F"
    for p <- others, do: assert(render(p) =~ "Graphboard")
  end

  test "a session ends at its date, also on an open page", %{ann: ann} do
    conn = browser(ann)
    {:ok, page, _} = conn |> get("/") |> live()
    root("update graphboard.session set ends_at = now() where hash = $1", [hash(conn)])
    assert conn |> get("/api/me") |> response(401)
    # what its clock sends each minute
    send(page.pid, {SignIn, :look})
    assert_redirect(page, "/sign-in", 2000)
    assert Access.sessions(ann["id"]) == []
  end

  test "a new password: whoever gives the one of now; the other sessions end at once", %{ann: ann} do
    mine = browser(ann)
    {:ok, other, _} = ann |> browser() |> get("/") |> live()
    {:ok, page, _} = mine |> get("/people") |> live()

    set = fn now, new ->
      page |> element("form[phx-submit=password]") |> render_submit(%{"password" => now, "new_password" => new})
    end

    assert set.("not it", @password) =~ "Nothing was changed"
    assert set.(ann["key"], "short") =~ "at least 12"
    assert set.(ann["key"], String.duplicate("é", 40)) =~ "at most 72"
    assert {:error, :wrong} = SignIn.sign_in(ann["name"], @password)
    assert render(other) =~ "Graphboard"
    assert set.(ann["key"], @password) =~ "Your password is set"
    assert_redirect(other, "/sign-in", 2000)
    assert {:ok, _} = SignIn.sign_in(ann["name"], @password)
    assert set.(@password, @password <> "!") =~ "Your password is set"
    assert {:error, :wrong} = SignIn.sign_in(ann["name"], @password)
  end

  test "whoever is removed, or has a new key, is out at once", %{owner: owner, ann: ann, bob: bob, board: b} do
    ready(ann)
    conn = browser(ann)
    {:ok, page, _} = conn |> get("/") |> live()
    {:ok, %{"key" => key}} = Access.new_key(owner, ann["id"])
    assert_redirect(page, "/sign-in", 2000)
    assert conn |> get("/api/me") |> response(401)
    assert Access.whose(ann["key"]) == nil
    for old <- [ann["key"], @password], do: assert({:error, :wrong} = SignIn.sign_in(ann["name"], old))

    conn = browser(%{ann | "key" => key})
    {:ok, page, _} = conn |> get("/people") |> live()
    assert {:ok, :ok} = Access.remove(owner, ann["id"])
    assert_redirect(page, "/sign-in", 2000)
    assert conn |> get("/api/me") |> response(401)
    assert {:error, :wrong} = SignIn.sign_in(ann["name"], key)
    # what they had is the admin's now
    assert Enum.any?(Access.boards(owner), &(&1["id"] == b and &1["owner"] == Access.me(owner)["name"]))
    assert Access.me(bob["id"])
  end

  test "one sees and ends only one's own sessions", %{ann: ann, bob: bob} do
    conn = browser(ann)
    browser(bob)
    [%{"id" => bobs}] = Access.sessions(bob["id"])
    assert {:error, :not_found} = Access.end_session(ann["id"], bobs)
    {:ok, page, _} = conn |> get("/people") |> live()
    assert render_click(page, "end", %{"id" => bobs}) =~ "not there any more"
    assert [%{"id" => ^bobs}] = Access.sessions(bob["id"])

    browser(ann)
    page = conn |> get("/people") |> live() |> elem(1)
    page |> element("button[phx-click=end]") |> render_click()
    assert [_] = Access.sessions(ann["id"])
  end

  describe "/people" do
    test "whoever manages a board gives, changes and takes access to it", %{ann: ann, bob: bob, n: n} do
      {:ok, page, html} = ann |> browser() |> get("/people") |> live()
      assert html =~ "anns#{n}"
      refute html =~ "bobs#{n}"
      refute html =~ "Everybody"
      may = fn -> for b <- Access.boards(bob["id"]), b["name"] == "anns#{n}", do: {b["write"], b["manage"]} end

      give = %{"name" => bob["name"], "level" => "read"}
      assert page |> element("form[phx-submit=grant]") |> render_submit(give) =~ "may now read anns#{n}"
      assert may.() == [{false, false}]
      assert page |> element("form[phx-change=grant]") |> render_change(%{"level" => "write"}) =~ "may now write to"
      assert may.() == [{true, false}]
      # to write is not to manage: it is not on bob's page, and Postgres refuses it
      {:ok, bobs, html} = bob |> browser() |> get("/people") |> live()
      refute html =~ "anns#{n}"
      claim = %{"board" => "anns#{n}", "name" => bob["name"], "level" => "manage"}
      assert render_click(bobs, "grant", claim) =~ "You may not"
      assert may.() == [{true, false}]
      page |> element("button[phx-click=grant]") |> render_click()
      assert may.() == []
    end

    test "an admin adds, puts in a role, gives a new key and removes", %{owner: owner, n: n} do
      admin = %{"name" => Access.me(owner)["name"], "key" => System.fetch_env!("GRAPHBOARD_OWNER_KEY")}
      {:ok, page, _} = admin |> browser() |> get("/people") |> live()

      add = fn name, kind ->
        page |> element("form[phx-submit=add]") |> render_submit(%{"name" => name, "kind" => kind})
      end

      find = fn name -> Enum.find(Access.principals(owner), &(&1["name"] == name)) end
      key = fn html -> Regex.run(~r/gb_[\w-]{32}/, html) |> hd() end

      first = key.(add.("cat#{n}", "person"))
      cat = find.("cat#{n}")
      assert Access.whose(first) == cat["id"]
      assert add.("cat#{n}", "agent") =~ "somebody of that name"
      assert add.("  ", "agent") =~ "A name is needed"
      assert render_click(page, "seen") =~ "Everybody"
      refute render(page) =~ first

      add.("team#{n}", "role")
      team = find.("team#{n}")["id"]
      page |> element("form[phx-submit=join]") |> render_submit(%{"who" => cat["id"], "role" => team})
      assert find.("cat#{n}")["roles"] == [team]
      page |> element("#p-#{cat["id"]} button.chip") |> render_click()
      assert find.("cat#{n}")["roles"] == []

      press = fn words -> page |> element("#p-#{cat["id"]} button", words) |> render_click() end
      press.("New key")
      assert Access.whose(first) == cat["id"]
      second = key.(press.("Make a new key"))
      assert {Access.whose(first), Access.whose(second)} == {nil, cat["id"]}
      press.("Remove")
      page |> element("#p-#{cat["id"]} .asked button.do") |> render_click()
      assert find.("cat#{n}") == nil
      assert render_click(page, "remove", %{"id" => owner}) =~ "nobody removes themselves"
    end

    test "Postgres refuses all of that to whoever is no admin", ctx do
      %{owner: owner, ann: ann, bob: bob, n: n} = ctx
      {:ok, role} = Access.principal(owner, "crew#{n}", "role")
      Access.join(owner, bob["id"], role["id"])
      # managing somebody's board is no way to it either
      Access.grant(bob["id"], "bobs#{n}", ann["name"], "manage")
      before = Access.principals(owner) |> Enum.filter(&(&1["name"] =~ ~r/#{n}\z/))
      {:ok, page, _} = ann |> browser() |> get("/people") |> live()

      for {event, params} <- [
            {"add", %{"name" => "eve#{n}", "kind" => "person"}},
            {"join", %{"who" => ann["id"], "role" => role["id"]}},
            {"leave", %{"id" => bob["id"], "role" => role["id"]}},
            {"new_key", %{"id" => bob["id"]}},
            {"remove", %{"id" => bob["id"]}}
          ],
          do: assert(render_click(page, event, params) =~ "You may not", event)

      assert before == Access.principals(owner) |> Enum.filter(&(&1["name"] =~ ~r/#{n}\z/))
      assert Access.whose(bob["key"]) == bob["id"]
      assert [%{"owner" => still}] = Enum.filter(Access.boards(owner), &(&1["name"] == "bobs#{n}"))
      assert still == bob["name"]
    end
  end
end

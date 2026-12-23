defmodule Graphboard.AttackTest do
  @moduledoc "What somebody tried who wanted more than they were given."
  use Graphboard.Case, async: true
  import ExUnit.CaptureLog
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  @endpoint Graphboard.Web.Endpoint

  describe "the log" do
    # over a socket, since it is the web server that logs what a request crashed on
    defp sent(who, path, body) do
      port = Application.fetch_env!(:graphboard, :port)
      headers = [{~c"authorization", ~c"Bearer #{who["key"]}"}]
      request = {~c"http://127.0.0.1:#{port}#{path}", headers, ~c"application/json", JSON.encode!(body)}
      {:ok, {{_, status, _}, _, answer}} = :httpc.request(:post, request, [], body_format: :binary)
      {status, answer}
    end

    test "holds no key and no text of a request that has not the right form, which is answered with 400", %{ann: ann, n: n} do
      wrong = [
        {"/api/add", %{"board" => %{"a" => "private words"}}},
        {"/api/add", %{"board" => "anns#{n}", "documents" => [%{"text" => "private words"}]}},
        {"/api/add", %{"board" => "anns#{n}", "documents" => [%{"uri" => "u", "text" => %{"private words" => 1}}]}},
        {"/api/add", %{"board" => "anns#{n}", "nodes" => ["private words"]}},
        {"/api/forget", %{"board" => %{"private words" => 1}}},
        {"/api/named", %{"text" => %{"private words" => 1}}},
        {"/api/recall", %{"query" => "private words", "limit" => "private words"}},
        {"/api/view", %{"ids" => [1], "text" => "private words"}},
        {"/api/neighbours", %{"ids" => [], "hops" => 2.5}}
      ]

      for {path, body} <- wrong do
        log =
          capture_log(fn ->
            send(self(), sent(ann, path, body))
            Process.sleep(30)
          end)

        assert_received {status, answer}
        assert {path, 400} == {path, status}
        assert %{"error" => _} = JSON.decode!(answer)
        refute log =~ ann["key"]
        refute log =~ "private words"
      end
    end

    test "holds no password and no new key when a page crashes" do
      Process.flag(:trap_exit, true)
      root = %{"name" => "owner", "key" => System.fetch_env!("GRAPHBOARD_OWNER_KEY")}
      {:ok, page, _} = root |> browser() |> get("/people") |> live()
      name = "x#{System.unique_integer([:positive])}"
      html = page |> element("form[phx-submit=add]") |> render_submit(%{"name" => name, "kind" => "agent"})
      [_, key] = Regex.run(~r/value="(gb_[^"]+)"/, html)

      log =
        capture_log(fn ->
          catch_exit(render_click(page, "password", %{"password" => "typed just now"}))
          Process.sleep(50)
        end)

      assert log =~ "handle_event/3"
      refute log =~ "typed just now"
      refute log =~ key
    end
  end

  describe "links between what is shared" do
    setup %{ann: ann, bob: bob, board: b, n: n} do
      {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("x"), thing("y")]})
      {:ok, :ok} = Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
      [x, y] = for k <- ["x", "y"], do: id(ann, b, k)
      %{x: x, y: y, link: %{"edges" => [%{"source" => x, "relation" => "about", "target" => y}]}}
    end

    test "one person's keep nobody else from theirs, and tell nobody that they are there", ctx do
      %{ann: ann, bob: bob, bobs: bobs, board: b, x: x, link: link} = ctx
      {:ok, private} = Access.board(ann["id"], "private#{ctx.n}")
      assert {:ok, %{"edges" => 1}} = Graph.add(ann["id"], private, link)
      # bob cannot tell that ann had linked them
      assert {:ok, %{"edges" => 1}} = Graph.add(bob["id"], bobs, link)
      # and ann is not kept from it by his
      assert {:ok, %{"edges" => 1}} = Graph.add(ann["id"], b, link)
      assert {:ok, %{"edges" => 0}} = Graph.add(ann["id"], b, link)
      # she sees two of the three, and is told once
      assert {:ok, %{"edges" => [_, _]}} = Graph.neighbours(ann["id"], [x])
      assert {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [x]})
      assert text =~ "- about: y" and not (text =~ "y; y")
    end
  end
end

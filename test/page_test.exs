defmodule Graphboard.PageTest.Beside do
  @moduledoc "A page beside the graph, for the tests: says who it is for, and crashes when told to."
  use Phoenix.LiveView
  def mount(_, %{"starts" => false}, _), do: raise("it does not start")
  def mount(_, %{"for" => name}, socket), do: {:ok, assign(socket, name: name, n: 0)}
  def handle_event("more", _, s), do: {:noreply, update(s, :n, &(&1 + 1))}
  def render(assigns), do: ~H|<p id="for">beside for {@name}, {@n}</p>|

  def init(_), do: nil
  def call(conn, _), do: Plug.Conn.send_resp(conn, 200, "file " <> Enum.join(conn.path_info, "/"))
end

defmodule Graphboard.PageTest do
  # the companion is one setting for all
  use Graphboard.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog
  alias Graphboard.{Glow, News}
  alias Graphboard.PageTest.Beside
  @endpoint Graphboard.Web.Endpoint

  setup %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("oak#{n}"), thing("elm#{n}")],
        "edges" => [link("oak#{n}", "depends_on", "elm#{n}")]
      })

    on_exit(fn -> Application.delete_env(:graphboard, :companion) end)
    %{oak: id(ann, b, "oak#{n}"), elm: id(ann, b, "elm#{n}")}
  end

  defp open(who) do
    {:ok, page, _} = who |> browser() |> get("/") |> live()
    page
  end

  defp laid(page) do
    [_, json] = Regex.run(~r/data-map="([^"]*)"/, page |> element("#map") |> render())
    json |> String.replace("&quot;", "\"") |> JSON.decode!()
  end

  defp soon(page, text), do: Enum.any?(1..60, fn _ -> render(page) =~ text || (Process.sleep(50) && false) end)

  defp beside(fun), do: Application.put_env(:graphboard, :companion, fun)
  defp given(session), do: %{view: Beside, session: session, title: "Helper", assets: Beside, script: "h.js"}

  describe "a thing laid out" do
    test "has what leads to it on one side and where it leads on the other", %{ann: ann, oak: oak, elm: elm} do
      page = open(ann)
      refute render_click(page, "open", %{"id" => elm}) =~ ~s(id="laid")
      page |> element("#thing button", "Lanes") |> render_click()
      map = laid(page)

      assert %{"layout" => "lanes", "groups" => [%{"title" => "depends on this", "column" => 0}, %{"id" => "this"}]} =
               map

      assert [%{"from" => "in:depends_on", "to" => ^elm, "label" => "depends on", "title" => told}] = map["links"]
      assert told =~ "oak" and told =~ "depends on" and told =~ "ontology: common"
      assert Enum.map(map["parts"], & &1["id"]) == [elm, oak]
      # it stays so for the next one that is opened
      render_click(page, "open", %{"id" => oak})
      assert [%{"from" => ^oak, "to" => "out:depends_on"}] = laid(page)["links"]
      page |> element("#thing button", "Rings") |> render_click()
      assert %{"layout" => "rings", "links" => [%{"from" => ^oak, "to" => ^elm}]} = laid(page)
      refute render_click(page, "laid", %{"as" => "graph"}) =~ ~s(id="laid")
    end
  end

  test "links of two kinds between the same two are one line that names both, and a kind can be hidden", %{
    ann: ann,
    board: b,
    n: n,
    oak: oak,
    elm: elm
  } do
    {:ok, _} = Graph.add(ann["id"], b, %{"edges" => [link("oak#{n}", "refers_to", "elm#{n}")]})
    page = open(ann)
    render_click(page, "open", %{"id" => oak})
    page |> element("#thing button", "Web") |> render_click()

    assert [%{"from" => ^oak, "to" => ^elm, "label" => "depends on, refers to", "title" => told}] = laid(page)["links"]
    assert told =~ "depends on" and told =~ "refers to" and told =~ "http://purl.org/dc/terms/requires"

    assert has_element?(page, ~s(#thing h3 a[href="/ontologies?term=refers_to#term-refers_to"]), "refers to")
    assert has_element?(page, ~s(#links button[aria-pressed="true"]), "refers to")

    page |> element("#links button", "refers to") |> render_click()
    assert_push_event(page, "unlink", %{kinds: ["refers_to"]})
    assert [%{"label" => "depends on"}] = laid(page)["links"]
    assert has_element?(page, ~s(#links button[aria-pressed="false"]), "refers to")

    {:ok, onto, html} = ann |> browser() |> get("/ontologies?term=depends_on") |> live()
    assert html =~ "Ontologies in use"
    assert has_element?(onto, "tr#term-depends_on.at", "http://purl.org/dc/terms/requires")
  end

  test "a question that only texts answer says so, and the tab says where one is", %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "documents" => [
          %{"uri" => "memo#{n}", "title" => "Memo", "text" => "The kettle#{n} is descaled on Fridays."}
        ]
      })

    page = open(ann)
    assert page_title(page) =~ "Graph · Graphboard"
    render_change(page, "ask", %{"query" => "when is the kettle#{n} descaled?"})
    assert_push_event(page, "asked", %{ids: [], texts: texts})
    assert texts > 0
  end

  describe "what is active" do
    test "is told to whom it is for, and of that only what they may see", %{ann: ann, bob: bob, oak: oak, n: n} do
      {anns, bobs} = {open(ann), open(bob)}
      Glow.tell(ann["id"], [{oak, 0.8}])
      assert_push_event anns, "glow", %{things: [[^oak, 0.8]], nodes: [%{"name" => "oak" <> _}]}
      refute_push_event bobs, "glow", %{}, 150
      # told to him too, it is still not his to see
      Glow.tell(bob["id"], [{oak, 0.8}])
      assert_push_event bobs, "glow", %{things: [], nodes: []}
      Glow.tell(:all, [{oak, 0.3}])
      assert_push_event bobs, "glow", %{things: [], nodes: []}
      Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
      Glow.tell(bob["id"], [{oak, 0.5}])
      assert_push_event bobs, "glow", %{things: [[^oak, 0.5]]}
      Glow.tell(:all, [])
    end

    test "holds for a page that is opened later, until whoever told it ends", %{ann: ann, oak: oak} do
      teller =
        spawn(fn ->
          receive(do: (:tell -> Glow.tell(ann["id"], [{oak, 2}, {"", -1}]))) && receive(do: (:end -> :ok))
        end)

      send(teller, :tell)
      page = open(ann)
      assert_push_event page, "glow", %{things: [[^oak, 1.0]]}
      send(teller, :end)
      assert_push_event page, "glow", %{things: []}
      refute_push_event open(ann), "glow", %{}, 100
    end
  end

  describe "the companion" do
    test "is not there when none is given", %{ann: ann} do
      page = open(ann)
      refute has_element?(page, "#beside")
      assert has_element?(page, "#graph")
      assert ann |> browser() |> get("/companion/h.js") |> response(404)
    end

    test "is there for whom the host says, with its files", %{ann: ann, bob: bob} do
      beside(&if(&1["name"] == ann["name"], do: given(%{"for" => &1["name"]})))
      page = open(ann)
      assert render(page) =~ "beside for #{ann["name"]}"
      assert ann |> browser() |> get("/") |> html_response(200) =~ ~s(src="/companion/h.js")
      assert ann |> browser() |> get("/companion/a/h.js") |> response(200) == "file a/h.js"
      refute has_element?(open(bob), "#beside")
      assert bob |> browser() |> get("/companion/h.js") |> response(404)
      assert build_conn() |> get("/companion/h.js") |> redirected_to() =~ "/sign-in"
    end

    # that the browser then starts it again, or gives it up, and draws on, was looked at in one: the client of these tests ends with it
    test "is a process of its own, which cannot take the graph with it", %{ann: ann} do
      beside(fn me -> given(%{"for" => me["name"]}) end)
      page = open(ann)
      child = find_live_child(page, "companion")
      assert render_click(child, "more") =~ ", 1"
      assert child.pid != page.pid
      {:links, links} = Process.info(child.pid, :links)
      refute page.pid in links
    end

    test "that cannot even be asked for is left out, and that is logged", %{ann: ann} do
      beside(fn _ -> raise "no" end)
      assert capture_log(fn -> refute has_element?(open(ann), "#beside") end) =~ "nothing is shown beside the graph: no"
    end

    test "is not started with the page, so one that does not start cannot take the page with it", %{ann: ann} do
      beside(fn _ -> given(%{"starts" => false}) end)
      # what the browser loads first has its place, and none of it
      assert ann |> browser() |> get("/") |> html_response(200) =~ ~s(id="beside")
    end
  end

  describe "what changed" do
    test "is told in words, with who did it", %{ann: ann, owner: owner, board: b, oak: oak, n: n} do
      {:ok, agent} = Access.principal(owner, "helper#{n}", "agent")
      Access.grant(ann["id"], "anns#{n}", agent["name"], "write")
      page = open(ann)
      {:ok, _} = Graph.add(agent["id"], b, %{"edges" => [link("elm#{n}", "about", "oak#{n}")]})
      name = agent["name"]
      assert %{kind: "agent", me: false} = pushed_by(page, name)
      told = page |> element("#told") |> render()
      assert told =~ ~s(class="by agent")

      # this parser leaves out the space between two elements
      assert LazyHTML.from_fragment(told) |> LazyHTML.text() |> String.replace(~r/\s+/, " ") =~
               "#{name} linked elm#{n} to oak#{n}(about)"

      # it can be followed to the thing
      assert page |> element(~s(#told li:last-child a[phx-value-id="#{oak}"])) |> render_click() =~ ~s(id="thing")
      {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("ash#{n}")]})
      assert soon(page, "ash#{n}")
      assert page |> element("#told") |> render() =~ "<b>You</b>"
    end

    test "many at once are one line, and an end that is not theirs to see is not named", ctx do
      %{ann: ann, bob: bob, bobs: bobs, oak: oak, n: n} = ctx
      Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
      {:ok, _} = Graph.add(bob["id"], bobs, %{"nodes" => for(i <- 1..9, do: thing("fir#{i}-#{n}"))})
      edge = %{"source" => ["Thing", "fir1-#{n}"], "relation" => "about", "target" => oak}
      {:ok, _} = Graph.add(bob["id"], bobs, %{"edges" => [edge]})
      Access.grant(ann["id"], "anns#{n}", bob["name"], nil)
      {:ok, changes} = Changes.last(bob["id"])

      assert [
               %{said: ["linked", %{name: "fir1" <> _}, "to", gone, %{relation: "about"}]},
               %{said: ["added", "9 things"], ids: ids}
             ] = News.lines(bob["id"], changes)

      assert gone =~ "not yours to see" and length(ids) == 9
    end

    test "since a moment ago is all that is kept, and grows", %{ann: ann, board: b, oak: oak, n: n} do
      page = open(ann)
      render_click(page, "changes")
      assert page |> element("#changes") |> render() =~ "oak#{n}"
      refute page |> element("#changes button", "From now") |> render_click() =~ "oak#{n}"
      assert_push_event page, "only", %{ids: [], minutes: 0}
      {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("ash#{n}")]})
      assert soon(page, "ash#{n}")
      page |> element("#changes button", "Hour") |> render_click()
      assert_push_event page, "only", %{ids: ids, minutes: 60}
      assert oak in ids
      page |> element("#changes button", "All") |> render_click()
      assert_push_event page, "only", %{ids: nil}
    end
  end

  test "the history is all that this person may see, in order, with what a thing was that is gone", ctx do
    %{ann: ann, bob: bob, elm: elm, n: n} = ctx
    {:ok, _} = Graph.forget(ann["id"], "anns#{n}", %{"nodes" => [["Thing", "elm#{n}"]]})
    # the change stream may still wait for the transactions of other tests
    page = open(ann)
    assert soon_history(page, fn rows -> Enum.any?(rows, &match?([_, "removed", "node", ^elm | _], &1)) end)
    render_hook(page, "history", %{"after" => nil})
    assert_reply page, %{rows: rows, people: people, cursor: cursor, more: true}
    assert [[_, "added", "node", _, 0], [_, "added", "node", _, 0], [_, "added", "edge", edge, 0] | gone] = rows

    assert Enum.sort(gone |> Enum.map(&Enum.drop(&1, 1))) == [
             ["removed", "edge", edge, 0],
             ["removed", "node", elm, 0]
           ]

    assert [%{me: true, kind: "person"}] = people
    render_hook(page, "history", %{"after" => cursor})
    assert_reply page, %{rows: [], more: false}
    page = open(bob)
    render_hook(page, "history", %{"after" => nil})
    assert_reply page, %{rows: [], more: false}
  end

  test "a board that is made while the page is open comes onto it, and the numbers of things are right", ctx do
    %{ann: ann, bob: bob, n: n} = ctx
    {page, bobs} = {open(ann), open(bob)}
    {:ok, new} = Access.board(ann["id"], "new#{n}")
    {:ok, _} = Graph.add(ann["id"], new, %{"nodes" => [thing("ash#{n}")]})
    assert_push_event page, "again", %{}, 3_000
    {:ok, _} = Graph.add(ann["id"], new, %{"nodes" => [thing("fig#{n}")]})
    assert soon(page, "fig#{n}")
    assert soon(page, ~s(new#{n} <span class="count">2</span>))
    refute render(bobs) =~ "new#{n}"
  end

  test "the legend names the kinds that are in the picture, and follows it", %{ann: ann, board: b, n: n} do
    page = open(ann)
    assert has_element?(page, ".legend li.k-Thing")
    refute has_element?(page, ".legend li.k-Decision")
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [%{"type" => "Decision", "key" => "d#{n}", "name" => "d#{n}"}]})
    assert Enum.any?(1..60, fn _ -> has_element?(page, ".legend li.k-Decision") || (Process.sleep(50) && false) end)
    render_click(page, "board", %{"name" => "anns#{n}"})
    refute has_element?(page, ".legend li")
    render_click(page, "board", %{"name" => "anns#{n}"})
    assert has_element?(page, ".legend li.k-Decision")
    {:ok, _} = Graph.forget(ann["id"], "anns#{n}", %{"nodes" => [["Decision", "d#{n}"]]})
    assert Enum.any?(1..60, fn _ -> !has_element?(page, ".legend li.k-Decision") || (Process.sleep(50) && false) end)
  end

  test "of many kinds that look the same the legend says how many", %{ann: ann, board: b, n: n} do
    nodes = for k <- ~w(Task Lane Process Gateway Activity), do: %{"type" => k, "key" => "#{k}#{n}", "name" => k}
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [%{"type" => "Decision", "key" => "d#{n}", "name" => "d"} | nodes]})
    page = open(ann)
    assert has_element?(page, ".legend li.k-Decision", "decision")
    assert has_element?(page, ~s(.legend li[title*="gateway"]), "6 other kinds")
    refute has_element?(page, ".legend li.k-Task")
  end

  test "a link that was retired goes from the picture", %{ann: ann, board: b, n: n} do
    page = open(ann)
    retired = Map.put(link("oak#{n}", "depends_on", "elm#{n}"), "status", "retired")
    {:ok, %{"edges" => 1}} = Graph.add(ann["id"], b, %{"edges" => [retired]})
    assert gone_told(page) != []
  end

  defp gone_told(page) do
    assert_push_event page, "changed", %{"gone" => gone}, 3_000
    if gone == [], do: gone_told(page), else: gone
  end

  # what others did just before may be told with it, or by itself first
  defp pushed_by(page, name) do
    assert_push_event page, "changed", %{"by" => by}, 3_000
    Enum.find(by, &(&1.name == name)) || pushed_by(page, name)
  end

  defp soon_history(page, fun) do
    Enum.any?(1..60, fn _ ->
      render_hook(page, "history", %{"after" => nil})
      assert_reply page, %{rows: rows}
      fun.(rows) || (Process.sleep(50) && false)
    end)
  end
end

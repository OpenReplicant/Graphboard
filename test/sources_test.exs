defmodule Graphboard.SourcesTest do
  # the steps are one list for all
  use Graphboard.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias Graphboard.{Belief, Expectation, Load, Step, World}
  alias Graphboard.Web.Known
  @endpoint Graphboard.Web.Endpoint

  defp open(who, path) do
    {:ok, page, _} = who |> browser() |> get(path) |> live()
    page
  end

  setup %{ann: ann, board: b, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "origin" => "papers#{n}",
        "nodes" => [thing("oak#{n}"), thing("elm#{n}")],
        "edges" => [link("oak#{n}", "depends_on", "elm#{n}")]
      })

    :ok
  end

  describe "/sources" do
    test "says who and what has written to each board that is one's own to see, and no other", ctx do
      %{ann: ann, bob: bob, n: n} = ctx
      shown = ann |> open("/sources") |> element("main") |> render()
      assert shown =~ "anns#{n}"
      assert shown =~ "papers#{n}"
      assert shown =~ ann["name"]
      assert shown =~ "2 things, 1 link, last"
      refute shown =~ "bobs#{n}"

      page = open(bob, "/sources")
      shown = render(page)
      assert shown =~ "bobs#{n}"
      assert shown =~ "Nothing has been written here yet."
      for hidden <- ["anns#{n}", "papers#{n}", ann["name"]], do: refute(shown =~ hidden)

      Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
      assert open(bob, "/sources") |> render() =~ "papers#{n}"
    end

    test "has every source there is, each with what it says of itself and its command", %{ann: ann} do
      page = open(ann, "/sources")
      names = Enum.map(Load.sources(), & &1.name)
      assert "git" in names and "folder" in names

      for k <- Load.sources() do
        assert is_binary(k.about) and is_binary(k.args), "#{k.name} says nothing of itself (about, args)"
        shown = page |> element("#source-#{k.name}") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

        assert shown =~ "bin/graphboard-load http://www.example.com:80 #{k.name} #{k.args}" or
                 shown =~ "bin/graphboard-load http://www.example.com #{k.name} #{k.args}"
      end

      assert page |> element("#source-folder") |> render() =~ "takes in what changes"
      refute page |> element("#source-git") |> render() =~ "takes in what changes"
    end

    test "lets an admin turn a step off and on and start it again, and shows steps to nobody else", ctx do
      %{ann: ann, owner: owner, n: n} = ctx
      name = "st#{n}"

      {:ok, _} =
        Step.add(owner, %{"name" => name, "runs" => "http://127.0.0.1:1", "board" => "anns#{n}", "active" => false})

      on_exit(fn -> Step.remove(owner, name) end)

      refute open(ann, "/sources") |> render() =~ name

      page = open(%{"name" => "owner", "key" => System.fetch_env!("GRAPHBOARD_OWNER_KEY")}, "/sources")
      step = "#step-#{name}"
      assert page |> element(step) |> render() =~ "It may read no board yet"
      assert has_element?(page, step <> " .state", "off")
      page |> element(step <> " button", "Turn on") |> render_click()
      assert has_element?(page, step <> " button", "Turn off")
      assert {:ok, steps} = Step.list(owner)
      assert Enum.find(steps, &(&1["name"] == name))["active"]
      page |> element(step <> " button", "Turn off") |> render_click()
      assert has_element?(page, step <> " .state", "off")

      page |> element(step <> " button", "Start again") |> render_click()
      assert page |> element(step <> " .asked button.do") |> render_click() =~ "#{name} starts from the beginning."

      # asked for all the same, by somebody who may not
      anns = open(ann, "/sources")
      assert render_click(anns, "turn", %{"name" => name, "on" => "true"}) =~ "you may not change it"
      assert render_click(anns, "again", %{"name" => name}) =~ "you may not change it"
      assert {:ok, steps} = Step.list(owner)
      refute Enum.find(steps, &(&1["name"] == name))["active"]
    end
  end

  describe "beside a thing" do
    # `notes` should be done and is not; `model` stopped three times and `notes` went on; two say different things of `oak`; a link was learned
    defp known_of(%{ann: ann, board: b, n: n}) do
      [model, notes, ada, bea] = keys = for k <- ~w(model notes ada bea), do: "#{k}#{n}"

      {:ok, _} =
        Graph.add(ann["id"], b, %{
          "nodes" => Enum.map(keys, &thing/1),
          "edges" => [link(notes, "depends_on", model)]
        })

      {:ok, _} =
        Graph.add(ann["id"], b, %{
          "origin" => "learned",
          "edges" => [
            Map.merge(link(ada, "depends_on", notes), %{"status" => "provisional", "props" => %{"seen" => 2, "of" => 2}})
          ]
        })

      rule = %{
        "name" => "stops",
        "when" => %{"running" => "no"},
        "links" => ["depends_on"],
        "then" => %{"works" => "no"},
        "within" => 10
      }

      {:ok, _} = World.rule(ann["id"], b, rule)

      tell = fn t, seen ->
        at = ~U[2026-12-01 10:00:00Z] |> DateTime.add(t) |> DateTime.to_iso8601()

        {:ok, _} =
          World.observe(
            ann["id"],
            b,
            for(
              {k, p, v} <- seen,
              do: %{"thing" => ["Thing", k], "property" => p, "value" => v, "at" => at, "acted" => p == "running"}
            )
          )
      end

      well = [{model, "works", "yes"}, {notes, "works", "yes"}]
      tell.(0, well)

      for t <- [100, 200, 300] do
        tell.(t, [{model, "running", "no"}])
        tell.(t + 2, [{model, "works", "no"}, {notes, "works", "yes"}])
        tell.(t + 12, [{model, "works", "no"}, {notes, "works", "yes"}])
        tell.(t + 20, [{model, "running", "yes"}])
        tell.(t + 30, well)
      end

      due = %{"name" => "signed off", "of" => %{"type" => "Thing", "key" => notes}, "until" => "signed"}
      {:ok, _} = Expectation.set(ann["id"], b, due)

      said = fn who, value, day ->
        %{
          "thing" => ["Thing", notes],
          "property" => "owner",
          "value" => value,
          "source" => ["Thing", who],
          "at" => "2026-12-#{day}T12:00:00Z",
          "evidence" => "#{who}.eml"
        }
      end

      {:ok, _} = Belief.state(ann["id"], b, [said.(ada, "Cy", "01"), said.(bea, "Dee", "02")])
      %{notes: id(ann, b, notes), model: id(ann, b, model), ada: id(ann, b, ada)}
    end

    defp see(page, thing) do
      render_click(page, "open", %{"id" => thing})
      render_async(page, 5_000)
    end

    defp words(page, selector),
      do:
        page
        |> element(selector)
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.replace(~r/\s+/, " ")

    test "is what is expected, what was learned and who disagrees, and a yes where one may write", ctx do
      %{ann: ann, bob: bob, n: n} = ctx
      %{notes: notes, ada: ada} = known_of(ctx)
      page = open(ann, "/")
      see(page, notes)

      expected = words(page, "#expected-#{notes}")
      assert expected =~ "1 missing"
      assert expected =~ "signed off: missing"
      # closed until asked for
      refute page |> element("#expected-#{notes}") |> render() =~ ~r/<details[^>]*\sopen[\s=>]/

      learned = words(page, "#learned-#{notes}")
      assert learned =~ "ada#{n} depends on notes#{n}"
      assert learned =~ "it followed 2 of 2 times"
      assert learned =~ ~r/notes#{n} depends on model#{n} ?What this link promises never came, in 3 looks./
      assert learned =~ "Rule “stops”, on this whole board: 3 of 6 predictions held"

      disputed = words(page, "#disputed-#{notes}")
      assert disputed =~ "This board believes the last word."
      assert disputed =~ ~r/Dee ?believed, \d+ % bea#{n}, 2 Dec 2026, trusted 80 %, from bea#{n}.eml/
      assert disputed =~ ~r/Cy ?\d+ %/

      Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
      bobs = open(bob, "/")
      see(bobs, notes)
      assert words(bobs, "#learned-#{notes}") =~ "Learned, not confirmed"
      refute has_element?(bobs, "#known button")
      edge = Known.read(ann["id"], node(ann, notes)).learned["links"] |> Enum.find(& &1["waiting"])
      render_click(bobs, "confirm", %{"link" => edge["id"]})
      assert [%{"status" => "provisional"}] = status(ann, edge["id"])

      page |> element("#known button", "Yes, it is so") |> render_click()
      assert [%{"status" => "confirmed"}] = status(ann, edge["id"])
      render_async(page, 5_000)
      refute words(page, "#learned-#{notes}") =~ "Learned, not confirmed"

      # the link whose promise never came can be retired, quietly, and stated again
      doubted = Known.read(ann["id"], node(ann, notes)).learned["links"] |> Enum.find(& &1["looked"])
      render_click(bobs, "retire", %{"link" => doubted["id"]})
      assert [%{"status" => "confirmed"}] = status(ann, doubted["id"])
      page |> element("#learned-link-#{doubted["id"]} button", "Retire this link") |> render_click()
      assert [%{"status" => "retired"}] = status(ann, doubted["id"])
      render_async(page, 5_000)
      refute has_element?(page, "#learned-link-#{doubted["id"]}")

      # the other end of it can be followed to
      see(page, ada)
      refute has_element?(page, "#learned-#{ada}")
    end

    test "says both of a link that waits and whose promise never came, once, and takes a no", ctx do
      %{ann: ann, n: n} = ctx
      %{notes: notes} = known_of(ctx)
      links = Known.read(ann["id"], node(ann, notes)).learned["links"]
      [never] = Enum.filter(links, & &1["looked"])

      # as when it was learned, and what it promises did not come after that
      {:ok, _} =
        DB.as(ann["id"], fn ->
          DB.all(
            "update graphboard.edge set status = 'provisional', origin = 'learned', props = $2 where id = $1::text::uuid returning id",
            [
              never["id"],
              %{"seen" => 2, "of" => 2}
            ]
          )
        end)

      page = open(ann, "/")
      see(page, notes)
      entry = "#learned-link-#{never["id"]}"

      assert words(page, entry) =~
               ~r/notes#{n} depends on model#{n} ?Learned, not confirmed: it followed 2 of 2 times. ?What this link promises never came, in 3 looks./

      assert has_element?(page, entry <> " button", "Yes, it is so")
      refute has_element?(page, entry <> " button", "Retire this link")
      page |> element(entry <> " button.no", "No") |> render_click()
      assert [%{"status" => "retired"}] = status(ann, never["id"])
      render_async(page, 5_000)
      refute has_element?(page, entry)
    end

    test "is not there when there is nothing, and tells nothing of a board that is not one's own", ctx do
      %{ann: ann, bob: bob, n: n, board: b} = ctx
      page = open(ann, "/")
      see(page, id(ann, b, "oak#{n}"))
      assert has_element?(page, "#thing")
      refute has_element?(page, "#known")

      %{notes: notes} = known_of(ctx)
      node = node(ann, notes)
      assert %{expected: [_], disputed: %{}} = Known.read(ann["id"], node)
      assert Known.read(bob["id"], node) == nil
    end

    defp node(who, id) do
      {:ok, node} =
        DB.as(who["id"], fn ->
          DB.one("select id, type, key, board from graphboard.node where id = $1::text::uuid", [id])
        end)

      node
    end

    defp status(who, edge) do
      {:ok, rows} =
        DB.as(who["id"], fn -> DB.all("select status from graphboard.edge where id = $1::text::uuid", [edge]) end)

      rows
    end
  end
end

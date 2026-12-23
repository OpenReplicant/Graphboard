defmodule Graphboard.ActionTest do
  use Graphboard.Case, async: true
  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest
  alias Graphboard.{Action, Expectation}
  @endpoint Graphboard.Web.Endpoint

  defp day(from_today), do: Date.utc_today() |> Date.add(from_today) |> Date.to_iso8601()

  # an invoice of 50 days ago that is to be paid within 30, and an agent that may write
  setup %{ann: ann, owner: owner, board: b, n: n} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("INV-7", %{"props" => %{"Issued" => day(-50)}})]})

    paid = %{
      "name" => "paid within 30 days",
      "of" => %{"type" => "Thing"},
      "from" => "Issued",
      "days" => 30,
      "until" => "Paid on"
    }

    {:ok, _} = Expectation.set(ann["id"], b, paid)
    {:ok, bot} = Access.principal(owner, "bot#{n}", "agent")
    Access.grant(ann["id"], "anns#{n}", bot["name"], "write")
    for name <- ["expect it later", "draft a follow-up"], do: {:ok, _} = Action.allow(ann["id"], b, name)
    %{bot: bot, late: late(ann, b)}
  end

  defp late(ann, b) do
    {:ok, d} =
      DB.as(ann["id"], fn ->
        DB.one("select id from graphboard.node where board = $1::text::uuid and type = 'Discrepancy'", [b])
      end)

    d && d["id"]
  end

  defp states(ann, b) do
    {:ok, %{"expectations" => [%{"things" => things}]}} = Expectation.standing(ann["id"], b)
    for {k, n} <- things, n > 0, into: %{}, do: {k, n}
  end

  defp later(thing, inputs, more \\ %{}),
    do: Map.merge(%{"action" => "expect it later", "thing" => thing, "inputs" => inputs}, more)

  defp draft(thing, text \\ "Is it on its way?"),
    do: %{"action" => "draft a follow-up", "thing" => thing, "inputs" => %{"to" => "ada@bell.example", "text" => text}}

  test "what is expected later is not late until that day has passed, and is told with who said so", %{
    ann: ann,
    board: b,
    late: late
  } do
    assert {:ok, %{"state" => "done"}} =
             Action.act(ann["id"], b, later(late, %{"day" => day(5), "reason" => "Ada wrote"}))

    wait_for(fn -> late(ann, b) == nil end)
    assert states(ann, b) == %{"waiting" => 1}

    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [id(ann, b, "INV-7")]})
    assert text =~ "now expected by: paid within 30 days: #{day(5)}"
    assert text =~ "about this: expect it later: INV-7"

    # the day after, it is late again, and in how many days is still told by the first day
    then = Date.add(Date.utc_today(), 6)
    assert {:ok, %{"expectations" => [%{"discrepancies" => [d]}]}} = Expectation.standing(ann["id"], b, nil, then)
    assert {to_string(d["due"]), to_string(d["first_due"]), d["days_late"]} == {day(5), day(-20), 1}

    {:ok, _} =
      Graphboard.World.observe(ann["id"], b, [
        %{"thing" => ["Thing", "INV-7"], "property" => "Paid on", "value" => day(0)}
      ])

    assert states(ann, b) == %{"met_late" => 1}
  end

  test "what should be so at any time may be expected later too", %{ann: ann, board: b} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [%{"type" => "Component", "key" => "gateway"}]})

    {:ok, _} =
      Expectation.set(ann["id"], b, %{"name" => "has an owner", "of" => %{"type" => "Component"}, "until" => "owner"})

    thing = ["Discrepancy", "expected: has an owner: Component gateway"]
    assert {:ok, %{"state" => "done"}} = Action.act(ann["id"], b, later(thing, %{"day" => day(0)}))

    stands = fn today ->
      {:ok, %{"expectations" => [e]}} = Expectation.standing(ann["id"], b, "has an owner", today)
      e["things"]
    end

    assert %{"waiting" => 1, "missing" => 0} = stands.(nil)
    assert %{"waiting" => 0, "missing" => 1} = stands.(Date.add(Date.utc_today(), 1))
  end

  test "an agent proposes and a person decides; what was changed before the yes is kept", %{
    ann: ann,
    bot: bot,
    board: b,
    late: late
  } do
    assert {:ok, %{"state" => "proposed", "id" => id}} = Action.act(bot["id"], b, draft(late))
    assert {:error, "that is proposed already" <> _} = Action.act(bot["id"], b, draft(late, "Again"))
    # nothing is done, and an agent does not say yes, neither to its own
    assert {:error, :forbidden} = Action.decide(bot["id"], id, true)

    assert {:ok, %{"state" => "done", "inputs" => %{"text" => "Dear Ada", "to" => "ada@bell.example"}}} =
             Action.decide(ann["id"], id, true, %{"inputs" => %{"text" => "Dear Ada"}, "why" => "friendlier"})

    assert {:ok, [a]} = Action.acts(ann["id"], b)
    assert %{"state" => "done", "why" => "friendlier", "proposed" => %{"text" => "Is it on its way?"}} = a
    assert {a["by"], a["decided_by"]} == {bot["name"], ann["name"]}
    assert {:error, "that is done already"} = Action.decide(ann["id"], id, true)
    assert {:error, "that is done already"} = Action.decide(ann["id"], id, false)
    # it is still late: nothing was sent
    assert states(ann, b) == %{"late" => 1}
  end

  test "a no leaves everything as it was, and whoever proposed it may take it back", %{
    ann: ann,
    bot: bot,
    board: b,
    late: late
  } do
    {:ok, %{"id" => id}} = Action.act(bot["id"], b, later(late, %{"day" => day(9)}))
    assert {:ok, %{"state" => "dismissed"}} = Action.decide(ann["id"], id, false, %{"why" => "nobody said so"})
    {:ok, %{"id" => id}} = Action.act(bot["id"], b, later(late, %{"day" => day(9)}))
    assert {:ok, %{"state" => "dismissed"}} = Action.decide(bot["id"], id, false)
    assert states(ann, b) == %{"late" => 1}
    {:ok, acts} = Action.acts(ann["id"], b, "dismissed")
    assert length(acts) == 2

    {:ok, n} =
      DB.as(ann["id"], fn ->
        DB.one("select count(*) as n from graphboard.node where board = $1::text::uuid and type = 'Action'", [b])
      end)

    assert n == %{"n" => 0}
  end

  test "a yes comes too late when it was put right meanwhile, and only one of two is counted", %{
    ann: ann,
    bot: bot,
    board: b,
    late: late
  } do
    {:ok, %{"id" => id}} = Action.act(bot["id"], b, later(late, %{"day" => day(9)}))
    done = for _ <- 1..4, do: Task.async(fn -> Action.decide(ann["id"], id, true) end)
    done = Task.await_many(done, 20_000)
    assert Enum.count(done, &match?({:ok, _}, &1)) == 1
    # what is waited for is not late any more
    wait_for(fn -> late(ann, b) == nil end)

    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("INV-8", %{"props" => %{"Issued" => day(-50)}})]})
    other = wait_for(fn -> late(ann, b) end)
    {:ok, %{"id" => id}} = Action.act(bot["id"], b, draft(other))

    {:ok, _} =
      Graphboard.World.observe(ann["id"], b, [
        %{"thing" => ["Thing", "INV-8"], "property" => "Paid on", "value" => day(0)}
      ])

    wait_for(fn -> late(ann, b) == nil end)
    assert {:error, "the thing is not there, or no longer"} = Action.decide(ann["id"], id, true)
    assert {:ok, %{"state" => "dismissed"}} = Action.decide(ann["id"], id, false)
  end

  test "who may: with read one may at most propose, when the board says so; of everyone another says yes", c do
    %{ann: ann, bob: bob, bot: bot, board: b, late: late, n: n} = c
    act = fn who, what -> Action.act(who["id"], b, what) end
    # it is not even told that there is such a thing
    assert {:error, "the thing is not there" <> _} = act.(bob, draft(late))
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    Access.grant(ann["id"], "anns#{n}", bot["name"], "read")
    for who <- [bob, bot], do: assert({:error, :forbidden} = act.(who, draft(late)))
    assert {:error, :forbidden} = Action.allow(bob["id"], b, "draft a follow-up", %{"propose" => "read"})

    {:ok, _} = Action.allow(ann["id"], b, "draft a follow-up", %{"propose" => "read"})
    assert {:ok, %{"state" => "proposed", "id" => id}} = act.(bot, draft(late))
    # he may read, so he is not one who says yes; nor does he do it himself
    assert {:error, :forbidden} = Action.decide(bob["id"], id, true)
    assert {:error, :forbidden} = Action.decide(bob["id"], id, false)
    {:ok, _} = Action.decide(ann["id"], id, false)
    assert {:error, :forbidden} = act.(bob, draft(late))
    assert {:ok, %{"state" => "proposed", "id" => id}} = act.(bob, Map.put(draft(late), "propose", true))
    {:ok, _} = Action.decide(ann["id"], id, false)

    {:ok, _} = Action.allow(ann["id"], b, "draft a follow-up", %{"ask" => "everyone"})
    assert {:ok, %{"state" => "proposed", "id" => id}} = act.(ann, draft(late))
    assert {:error, "somebody else has to say yes to this"} = Action.decide(ann["id"], id, true)
    Access.grant(ann["id"], "anns#{n}", bob["name"], "write")
    assert {:ok, %{"state" => "done"}} = Action.decide(bob["id"], id, true)

    # nobody writes past the two functions
    for sql <- [
          "update graphboard.act set state = 'done'",
          "insert into graphboard.act (board, action, node, target, name, inputs, state) select board, action, node, target, name, inputs, 'done' from graphboard.act"
        ],
        do: assert({:error, :forbidden} = DB.as(ann["id"], fn -> DB.all(sql) end))

    {:ok, %{"on" => false}} = Action.allow(ann["id"], b, "draft a follow-up", %{"on" => false})
    assert {:error, "this board has not turned on" <> _} = act.(ann, draft(late))
  end

  test "what is wrong with an act is said, and then nothing of it is done", %{ann: ann, board: b, late: late} do
    for {inputs, why} <- [
          {%{}, "day is missing"},
          {%{"day" => "soon"}, "day is a day such as"},
          {%{"day" => day(-1)}, "day is over already"},
          {%{"day" => day(1), "x" => "y"}, "it takes no x"}
        ] do
      assert {:error, said} = Action.act(ann["id"], b, later(late, inputs))
      assert said =~ why
    end

    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("oak")]})

    assert {:error, "expect it later is for a Discrepancy, and that is a Thing"} =
             Action.act(ann["id"], b, later(["Thing", "oak"], %{"day" => day(1)}))

    assert {:error, "the thing is not there" <> _} =
             Action.act(ann["id"], b, later(["Discrepancy", "no"], %{"day" => day(1)}))

    assert {:error, "there is no action called fly"} = Action.act(ann["id"], b, %{"action" => "fly", "thing" => late})
    assert {:ok, []} = Action.acts(ann["id"], b)
  end

  test "an admin adds an action, which may add things too; braces that somebody writes are only words", %{
    ann: ann,
    owner: owner,
    board: b,
    n: n
  } do
    name = "record a payment #{n}"

    pay = %{
      "name" => name,
      "of" => %{"type" => "Thing", "where" => %{"kind" => "invoice"}, "unless" => %{"Status" => "void"}},
      "about" => "Money came for it.",
      "inputs" => [
        %{"name" => "amount", "kind" => "number", "about" => "how much"},
        %{"name" => "how", "kind" => "choice", "choices" => ["bank", "cash"], "about" => "how it came"},
        %{"name" => "note", "kind" => "text", "required" => false, "about" => "anything else"}
      ],
      "does" => [
        %{
          "add" => %{
            "nodes" => [
              %{
                "type" => "Thing",
                "key" => "payment of {thing.key}",
                "name" => "{amount} by {how}",
                "props" => %{"note" => "{note}"}
              }
            ],
            "edges" => [
              %{
                "source" => ["Thing", "payment of {thing.key}"],
                "relation" => "refers_to",
                "target" => ["Thing", "{thing.key}"]
              }
            ]
          }
        },
        %{"set" => "Status", "to" => "paid"}
      ]
    }

    assert {:error, :forbidden} = Action.define(ann["id"], pay)

    assert {:error, "an action has in `does` only inputs that it has"} =
             Action.define(owner, %{pay | "does" => [%{"set" => "x", "to" => "{sum}"}]})

    assert {:ok, _} = Action.define(owner, pay)
    {:ok, _} = Action.allow(ann["id"], b, name)

    act = fn inputs ->
      Action.act(ann["id"], b, %{"action" => name, "thing" => ["Thing", "INV-7"], "inputs" => inputs})
    end

    given = %{"amount" => 1840, "how" => "bank", "note" => "{thing.key} {how}"}
    assert {:error, _} = act.(given)
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("INV-7", %{"props" => %{"kind" => "invoice"}})]})

    assert [^name] =
             for(%{"name" => a, "called" => nil} <- elem(Action.for_thing(ann["id"], id(ann, b, "INV-7")), 1), do: a)

    assert {:error, _} = act.(%{given | "how" => "gold"})
    assert {:ok, %{"state" => "done"}} = act.(given)

    {:ok, %{"nodes" => [p]}} = Graph.neighbours(ann["id"], [id(ann, b, "payment of INV-7")], hops: 0)
    assert {p["name"], p["props"]["note"]} == {"1840 by bank", "{thing.key} {how}"}

    # what goes wrong half way undoes all of it
    {:ok, _} = Action.define(owner, %{pay | "does" => pay["does"] ++ [%{"set" => "x", "to" => "{thing.nothing}"}]})
    {:ok, before} = Action.acts(ann["id"], b)
    assert {:error, "there is no thing.nothing" <> _} = act.(%{given | "amount" => 1})
    assert {:ok, ^before} = Action.acts(ann["id"], b)
    {:ok, %{"nodes" => [p]}} = Graph.neighbours(ann["id"], [id(ann, b, "payment of INV-7")], hops: 0)
    assert p["name"] == "1840 by bank"
  end

  test "one of a wider kind is for all that are narrower, and for no other", %{ann: ann, owner: owner, board: b, n: n} do
    {:ok, _} =
      Graphboard.Vocabulary.add(owner, %{
        "name" => "papers#{n}",
        "terms" => [
          %{"name" => "Letter#{n}", "kind" => "thing", "about" => "x"},
          %{"name" => "Reminder#{n}", "kind" => "thing", "parent" => "Letter#{n}", "about" => "x"}
        ]
      })

    name = "file it #{n}"

    file = %{
      "name" => name,
      "of" => %{"type" => "Letter#{n}"},
      "about" => "It is done with.",
      "does" => [%{"set" => "filed", "to" => "yes"}]
    }

    {:ok, _} = Action.define(owner, file)
    {:ok, _} = Action.allow(ann["id"], b, name)
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [%{"type" => "Reminder#{n}", "key" => "r"}]})
    assert {:ok, [%{"name" => ^name}]} = Action.for_thing(ann["id"], id(ann, b, "r"))
    {:ok, others} = Action.for_thing(ann["id"], id(ann, b, "INV-7"))
    refute name in Enum.map(others, & &1["name"])
    act = &Action.act(ann["id"], b, %{"action" => name, "thing" => &1})
    assert {:ok, %{"state" => "done"}} = act.(["Reminder#{n}", "r"])
    assert {:error, "file it" <> _} = act.(["Thing", "INV-7"])
  end

  test "an agent is told what may be done, and proposes it, over MCP", c do
    %{ann: ann, bob: bob, bot: bot, board: b, late: late} = c
    alias Graphboard.Web.MCP.Tools
    tool = fn who, name, args -> Tools.call(who["id"], name, args) end
    has? = fn who -> "act" in Enum.map(Tools.tools(who["id"]), & &1["name"]) end
    # it is offered where there is something to do
    assert {has?.(bot), has?.(bob)} == {true, false}
    assert :no_tool = tool.(bob, "act", %{"action" => "expect it later", "thing" => late})

    {:ok, text} = tool.(bot, "about", %{"things" => ["Thing/INV-7"]})
    assert text =~ ~s|"expect it later" (as INV-7 is late: paid within 30 days): Somebody|

    assert text =~
             "`day` (a day such as 2026-12-31, not before today): the day that was named; `reason` (text, may be left out)"

    assert text =~ "It then waits for the yes of a person."
    # of what is told together it is said once, and to nobody who did not ask
    {:ok, %{"text" => text}} = Graph.view(bot["id"], "about", %{"ids" => [late], "actions" => true})
    assert length(String.split(text, "expect it later")) == 2
    {:ok, %{"text" => text}} = Graph.view(bot["id"], "about", %{"ids" => [late]})
    refute text =~ "may be done"

    act = fn thing, inputs ->
      tool.(bot, "act", %{"action" => "expect it later", "thing" => thing, "inputs" => inputs})
    end

    assert {:error, "Nothing was done: expect it later: day is missing" <> more} = act.(late, %{})
    assert more =~ "What may be done about it:" and more =~ "draft a follow-up"
    assert {:error, "Nothing is known by" <> _} = act.("Thing/no", %{"day" => day(3)})
    assert {:error, "`inputs` is to be of type object."} = act.(late, "soon")
    assert {:error, _} = act.(late, %{"day" => day(3), "reason" => "a" <> <<0>>})
    assert {:ok, []} = Action.acts(ann["id"], b)
    # by the invoice, by its name, and by the name of what is late
    for thing <- ["Thing/INV-7", "INV-7 is late: paid within 30 days", late] do
      assert {:ok, "Proposed: expect it later, INV-7 is late" <> said} = act.(thing, %{"day" => day(3)})
      assert said =~ "It is not done"
      {:ok, [%{"id" => id, "target" => ["Discrepancy", _]}]} = Action.acts(ann["id"], b, "proposed")
      {:ok, _} = Action.decide(ann["id"], id, false)
    end

    # late in two ways: which is meant has to be said
    {:ok, _} =
      Expectation.set(ann["id"], b, %{"name" => "has a customer", "of" => %{"type" => "Thing"}, "until" => "Customer"})

    assert {:ok, may} = Action.for_thing(ann["id"], id(ann, b, "INV-7"))
    assert length(may) == 4

    assert {:error, "Nothing was done: \"Thing/INV-7\" may be any of these: " <> _} =
             act.("Thing/INV-7", %{"day" => day(3)})

    assert {:error, "that may be meant of more than one" <> _} =
             Action.act(ann["id"], b, later(["Thing", "INV-7"], %{"day" => day(3)}))

    assert {:ok, "Proposed" <> _} = act.(late, %{"day" => day(3)})

    # an id says which board is meant, and only to those who may see it
    assert {:error, :not_found} = Action.act(bob["id"], nil, later(late, %{"day" => day(3)}))
    assert {:error, :not_found} = Action.act(ann["id"], nil, later(["Thing", "INV-7"], %{"day" => day(3)}))
    assert {:ok, %{"state" => "done"}} = Action.act(ann["id"], nil, draft(late))
  end

  test "over the API", %{ann: ann, bot: bot, late: late, n: n} do
    board = "anns#{n}"

    call = fn key, method, path, body ->
      url = "http://127.0.0.1:#{System.get_env("GRAPHBOARD_PORT", "8120")}/api#{path}"
      head = [{~c"authorization", ~c"Bearer #{key}"}]

      request =
        if method == :get,
          do: {to_charlist(url), head},
          else: {to_charlist(url), head, ~c"application/json", JSON.encode!(body)}

      {:ok, {{_, status, _}, _, said}} = :httpc.request(method, request, [], body_format: :binary)
      {status, JSON.decode!(said)}
    end

    assert {200, actions} = call.(bot["key"], :get, "/actions?board=#{board}", nil)

    assert %{"on" => true, "ask" => "agents", "inputs" => [%{"name" => "to"} | _]} =
             Enum.find(actions, &(&1["name"] == "draft a follow-up"))

    assert {200, %{"state" => "proposed", "id" => id}} =
             call.(bot["key"], :post, "/act", draft(late))

    assert {200, [%{"id" => ^id}]} = call.(ann["key"], :get, "/acts?state=proposed", nil)
    assert {400, _} = call.(ann["key"], :post, "/decide", %{"act" => id})
    assert {400, _} = call.(ann["key"], :post, "/decide", %{"act" => "x", "yes" => true})
    assert {403, _} = call.(bot["key"], :post, "/decide", %{"act" => id, "yes" => true})
    assert {200, %{"state" => "done"}} = call.(ann["key"], :post, "/decide", %{"act" => id, "yes" => true})
    assert {404, _} = call.(ann["key"], :get, "/acts?board=bobs#{n}", nil)

    assert {200, %{"on" => false}} =
             call.(ann["key"], :post, "/allow", %{"board" => board, "action" => "draft a follow-up", "on" => false})
  end

  test "on the page: what waits is read, changed and answered, and a thing has its buttons", %{
    ann: ann,
    bot: bot,
    board: b,
    late: late
  } do
    {:ok, page, _} = ann |> browser() |> get("/") |> live()
    refute render(page) =~ "To decide"
    {:ok, _} = Action.act(bot["id"], b, draft(late, "Is <b>it</b> on its way?"))
    wait_for(fn -> render(page) =~ "To decide" end)
    html = page |> element("button[phx-click=waiting]") |> render_click()
    assert html =~ "draft a follow-up" and html =~ bot["name"] and html =~ "Is &lt;b&gt;it&lt;/b&gt; on its way?"

    page
    |> element("#waiting form")
    |> render_submit(%{"inputs" => %{"to" => "ada@bell.example", "text" => "Dear Ada"}, "yes" => "true"})

    wait_for(fn -> render(page) =~ "Nothing waits." end)
    assert {:ok, [%{"state" => "done", "inputs" => %{"text" => "Dear Ada"}}]} = Action.acts(ann["id"], b)

    html = render_click(page, "open", %{"id" => late})
    assert html =~ "expect it later"
    form = "#actions form[data-action='expect it later']"
    assert page |> element(form) |> render_submit(%{"inputs" => %{"day" => day(-3)}}) =~ "is over already"
    page |> element(form) |> render_submit(%{"inputs" => %{"day" => day(3)}})
    assert states(ann, b) == %{"waiting" => 1}
  end

  defp action(owner, ann, b, name, inputs, does) do
    spec = %{"name" => name, "of" => %{"type" => "Thing"}, "about" => "x", "inputs" => inputs, "does" => does}
    {:ok, _} = Action.define(owner, spec)
    {:ok, _} = Action.allow(ann["id"], b, name)
    spec
  end

  test "a yes on the page does not add a choice that was not proposed", c do
    %{ann: ann, bot: bot, owner: owner, board: b, n: n} = c
    name = "note it #{n}"

    action(
      owner,
      ann,
      b,
      name,
      [%{"name" => "refund", "kind" => "choice", "choices" => ["full", "none"], "required" => false, "about" => "x"}],
      []
    )

    {:ok, %{"state" => "proposed"}} = Action.act(bot["id"], b, %{"action" => name, "thing" => ["Thing", "INV-7"]})
    {:ok, page, _} = ann |> browser() |> get("/") |> live()
    page |> element("button[phx-click=waiting]") |> render_click()

    # nothing was proposed, so the form must offer "nothing": a browser sends the first option of a select that has none selected
    assert has_element?(page, ~s(#waiting select option[value=""])), render(element(page, "#waiting select"))
  end

  test "what is approved does what it did when it was proposed", c do
    %{ann: ann, bot: bot, owner: owner, board: b, n: n} = c
    name = "tag it #{n}"
    spec = action(owner, ann, b, name, [], [%{"set" => "tag", "to" => "seen"}])

    {:ok, %{"id" => id}} = Action.act(bot["id"], b, %{"action" => name, "thing" => ["Thing", "INV-7"]})
    # redefined while it waits: the person still sees the same name, thing and inputs
    {:ok, _} = Action.define(owner, %{spec | "does" => [%{"set" => "Paid on", "to" => "2020-01-01"}]})
    result = Action.decide(ann["id"], id, true)
    assert match?({:error, _}, result), "the yes went through with other effects: #{inspect(result)}"
  end

  test "a yes right after it was paid is refused", %{ann: ann, owner: _, bot: bot, board: b} do
    late =
      wait_for(fn ->
        {:ok, d} =
          DB.as(ann["id"], fn ->
            DB.one("select id from graphboard.node where board = $1::text::uuid and type = 'Discrepancy'", [b])
          end)

        d && d["id"]
      end)

    {:ok, %{"id" => id}} =
      Action.act(bot["id"], b, %{
        "action" => "draft a follow-up",
        "thing" => late,
        "inputs" => %{"to" => "a", "text" => "pay"}
      })

    {:ok, _} =
      Graphboard.World.observe(ann["id"], b, [
        %{"thing" => ["Thing", "INV-7"], "property" => "Paid on", "value" => day(0)}
      ])

    assert {:error, _} = Action.decide(ann["id"], id, true)
  end
end

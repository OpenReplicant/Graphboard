defmodule Graphboard.ExpectationTest do
  use Graphboard.Case, async: true
  alias Graphboard.Expectation

  defp ago(days), do: Date.utc_today() |> Date.add(-days) |> Date.to_iso8601()

  # a table of invoices, each `{key, its cells}`
  defp put(ann, b, table, rows) do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [
          %{"type" => "Table", "key" => table}
          | for(
              {key, cells} <- rows,
              do: %{"type" => "Row", "key" => "#{table}!#{key}", "name" => key, "props" => %{"cells" => cells}}
            )
        ],
        "edges" =>
          for(
            {key, _} <- rows,
            do: %{"source" => ["Row", "#{table}!#{key}"], "relation" => "part_of", "target" => ["Table", table]}
          )
      })
  end

  defp paid(more \\ %{}) do
    Map.merge(
      %{
        "name" => "paid within 30 days",
        "of" => %{"type" => "Row", "part_of" => ["Table", "invoices"]},
        "from" => "Issued",
        "days" => 30,
        "until" => "Paid on"
      },
      more
    )
  end

  defp discrepancies(ann, b) do
    sql = """
    select d.name, n.key, d.props->>'due' as due from graphboard.node d left join graphboard.edge e on e.source = d.id and e.relation = 'about' left join graphboard.node n on n.id = e.target
     where d.board = $1::text::uuid and d.type = 'Discrepancy' order by n.key
    """

    {:ok, rows} = DB.as(ann["id"], fn -> DB.all(sql, [b]) end)
    Enum.map(rows, & &1["key"])
  end

  test "how each stands, how it usually goes, and what is late, with how it goes for that customer", %{
    ann: ann,
    board: b
  } do
    put(ann, b, "invoices", [
      {"I-1", %{"Issued" => ago(100), "Paid on" => ago(90), "Customer" => "Bell"}},
      {"I-2", %{"Issued" => ago(100), "Paid on" => ago(88), "Customer" => "Bell"}},
      {"I-3", %{"Issued" => ago(100), "Paid on" => ago(40), "Customer" => "Cole"}},
      {"I-4", %{"Issued" => ago(31), "Customer" => "Bell"}},
      {"I-5", %{"Issued" => ago(30), "Customer" => "Bell"}},
      {"I-6", %{"Issued" => ago(80), "Paid on" => "", "Customer" => "Cole"}},
      {"I-7", %{"Customer" => "Cole"}},
      {"I-8", %{"Issued" => ago(80), "Paid on" => "soon", "Customer" => "Cole"}},
      {"I-9", %{"Issued" => "03/04/2026"}}
    ])

    # of another table, so nothing is expected of it
    put(ann, b, "quotes", [{"Q-1", %{"Issued" => ago(100)}}])

    assert {:ok, s} = Expectation.set(ann["id"], b, paid(%{"alike" => "Customer"}))

    assert s["things"] == %{
             "met" => 2,
             "met_late" => 1,
             "waiting" => 1,
             "late" => 2,
             "missing" => 0,
             "undated" => 1,
             "unreadable" => 2
           }

    assert Enum.sort(s["examples"]) == ["03/04/2026", "soon"]
    assert s["usually"] == %{"days" => 12, "in_time" => 2, "of" => 5}

    assert [
             %{
               "name" => "I-6",
               "days_late" => 50,
               "alike" => %{"is" => "Cole", "days" => 60, "in_time" => 0, "of" => 2}
             },
             %{"name" => "I-4", "days_late" => 1, "alike" => %{"is" => "Bell", "days" => 12, "in_time" => 2, "of" => 3}}
           ] = s["discrepancies"]

    assert discrepancies(ann, b) == ["invoices!I-4", "invoices!I-6"]
    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [id(ann, b, "invoices!I-6")]})
    assert text =~ "I-6 is late: paid within 30 days"

    # tomorrow
    assert {:ok, %{"expectations" => [%{"things" => %{"late" => 3, "waiting" => 0}}]}} =
             Expectation.standing(ann["id"], b, "paid within 30 days", Date.add(Date.utc_today(), 1))

    due = "select board from graphboard.expectations_due($1)"
    wait_for(fn -> %{"board" => b} not in DB.system(due, [Date.utc_today()]) end)
    assert %{"board" => b} in DB.system(due, [Date.add(Date.utc_today(), 1)])
  end

  test "nobody asks: what is paid is no longer late, and what is put right is", %{ann: ann, board: b} do
    put(ann, b, "invoices", [{"I-1", %{"Issued" => ago(50)}}, {"I-2", %{"Issued" => ago(5)}}])
    {:ok, _} = Expectation.set(ann["id"], b, paid())
    assert discrepancies(ann, b) == ["invoices!I-1"]
    {:ok, %{"cursor" => cursor}} = Changes.since(ann["id"], "now", 0)

    put(ann, b, "invoices", [{"I-1", %{"Issued" => ago(50), "Paid on" => ago(1)}}, {"I-2", %{"Issued" => ago(45)}}])
    wait_for(fn -> discrepancies(ann, b) == ["invoices!I-2"] end)

    # it is a change like any other
    {:ok, %{"changes" => changes}} = Changes.since(ann["id"], cursor)
    assert Enum.any?(changes, &(&1["op"] == "added" and &1["data"]["type"] == "Discrepancy"))
    assert Enum.any?(changes, &(&1["op"] == "removed" and &1["data"]["type"] == "Discrepancy"))

    # a date that was wrong
    put(ann, b, "invoices", [{"I-2", %{"Issued" => ago(60)}}])

    wait_for(fn ->
      {:ok, [%{"due" => due}]} =
        DB.as(ann["id"], fn ->
          DB.all(
            "select props->>'due' as due from graphboard.node where board = $1::text::uuid and type = 'Discrepancy'",
            [b]
          )
        end)

      due == ago(30)
    end)

    # the invoice itself is gone
    {:ok, _} =
      Graph.forget(ann["id"], ann["name"] |> String.replace("ann", "anns"), %{"nodes" => [["Row", "invoices!I-2"]]})

    wait_for(fn -> discrepancies(ann, b) == [] end)
  end

  test "done by something that is linked to it, or by a value; only of those that have it", %{ann: ann, board: b} do
    quote = &%{"Accepted" => ago(&1), "Status" => &2}

    put(ann, b, "quotes", [
      {"Q-1", quote.(20, "Accepted")},
      {"Q-2", quote.(20, "accepted")},
      {"Q-3", quote.(20, "lost")},
      {"Q-4", quote.(20, "accepted")}
    ])

    put(ann, b, "invoices", [{"I-1", %{"Issued" => ago(18)}}, {"I-2", %{"Issued" => ago(2)}}])
    put(ann, b, "notes", [{"N-1", %{"Issued" => ago(19)}}])

    refers = fn a, q ->
      %{
        "source" => ["Row", a],
        "relation" => "refers_to",
        "target" => ["Row", "quotes!" <> q],
        "status" => "provisional"
      }
    end

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "edges" => [refers.("invoices!I-1", "Q-1"), refers.("invoices!I-2", "Q-2"), refers.("notes!N-1", "Q-4")]
      })

    invoiced = %{
      "name" => "invoiced within a week",
      "of" => %{"type" => "Row", "part_of" => ["Table", "quotes"], "where" => %{"Status" => "accepted"}},
      "from" => "Accepted",
      "days" => 7,
      "until" => %{"link" => "refers_to", "part_of" => ["Table", "invoices"], "property" => "Issued"}
    }

    assert {:ok, %{"things" => %{"met" => 1, "met_late" => 1, "late" => 1}, "discrepancies" => [%{"name" => "Q-4"}]}} =
             Expectation.set(ann["id"], b, invoiced)

    settled = %{
      invoiced
      | "name" => "settled",
        "of" => %{"type" => "Row", "part_of" => ["Table", "quotes"], "unless" => %{"Status" => ["lost", "void"]}},
        "until" => %{"property" => "Status", "is" => ["ACCEPTED"]}
    }

    assert {:ok, %{"things" => %{"met" => 3, "late" => 0}}} = Expectation.set(ann["id"], b, settled)

    assert {:ok, %{"expectations" => [%{"name" => "invoiced within a week"}, %{"name" => "settled"}]}} =
             Expectation.standing(ann["id"], b)
  end

  defp states(standing), do: Map.reject(standing["things"], fn {_, n} -> n == 0 end)

  test "at any time: each part has an owner, and a requirement that it meets", %{ann: ann, board: b} do
    part = fn key, props -> %{"type" => "Part", "key" => key, "props" => props} end

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [
          part.("pump", %{"owner" => "Bell"}),
          part.("valve", %{"owner" => " "}),
          part.("tank", %{}),
          %{"type" => "Requirement", "key" => "flow"}
        ],
        "edges" => [%{"source" => ["Part", "pump"], "relation" => "satisfies", "target" => ["Requirement", "flow"]}]
      })

    owned = %{"name" => "has an owner", "of" => %{"type" => "Part"}, "until" => "owner"}
    assert {:ok, s} = Expectation.set(ann["id"], b, owned)
    assert states(s) == %{"met" => 1, "missing" => 2}
    assert [%{"name" => "tank", "state" => "missing"} = tank, %{"name" => "valve"}] = s["discrepancies"]
    refute is_map_key(tank, "due")
    assert discrepancies(ann, b) == ["tank", "valve"]

    needed = %{
      "name" => "is needed",
      "of" => %{"type" => "Part", "key" => "pump"},
      "until" => %{"link" => "satisfies", "way" => "out"}
    }

    assert {:ok, s} = Expectation.set(ann["id"], b, needed)
    assert states(s) == %{"met" => 1}
    needs = %{needed | "name" => "is met", "of" => %{"type" => "Requirement"}, "until" => %{"link" => "satisfies"}}
    assert {:ok, s} = Expectation.set(ann["id"], b, needs)
    assert states(s) == %{"met" => 1}

    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [part.("tank", %{"owner" => "Cole"})]})
    wait_for(fn -> discrepancies(ann, b) == ["valve"] end)
  end

  test "what is observed: what runs works, seen a moment after it does not", %{ann: ann, board: b} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => for(k <- ~w(gateway page), do: %{"type" => "Component", "key" => k, "props" => %{"works" => "yes"}})
      })

    see = fn thing, property, value ->
      {:ok, _} =
        Graphboard.World.observe(ann["id"], b, [
          %{"thing" => ["Component", thing], "property" => property, "value" => value}
        ])
    end

    for t <- ~w(gateway page), do: see.(t, "running", "yes")

    works = %{
      "name" => "works",
      "of" => %{"type" => "Component", "where" => %{"running" => "yes"}},
      "until" => %{"property" => "works", "is" => "yes"}
    }

    assert {:ok, s} = Expectation.set(ann["id"], b, works)
    assert states(s) == %{"met" => 2}

    # nothing else changes in the graph, and what it says of itself is older
    see.("gateway", "works", "no")
    wait_for(fn -> discrepancies(ann, b) == ["gateway"] end)
    {:ok, %{"text" => text}} = Graph.view(ann["id"], "about", %{"ids" => [id(ann, b, "gateway")]})
    assert text =~ "gateway is not as expected: works"
    see.("gateway", "works", "yes")
    wait_for(fn -> discrepancies(ann, b) == [] end)
    # stopped on purpose, so nothing is expected of it
    see.("page", "running", "no")
    see.("page", "works", "no")
    Process.sleep(1_500)
    assert discrepancies(ann, b) == []
  end

  test "what goes on coming: the last one counts, and one that has never come is told", %{ann: ann, board: b} do
    put(ann, b, "payments", [{"P-1", %{"Date" => ago(30)}}, {"P-2", %{"Date" => ago(9)}}, {"P-3", %{"Date" => "?"}}])
    put(ann, b, "refunds", [{"R-1", %{"Date" => ""}}])

    come =
      &%{
        "name" => "#{&1} come",
        "of" => %{"type" => "Table", "key" => &1},
        "from" => %{"link" => "part_of", "property" => "Date"},
        "days" => 7
      }

    assert {:ok, s} = Expectation.set(ann["id"], b, come.("payments"))
    assert states(s) == %{"late" => 1}
    assert [%{"days_late" => 2, "name" => "payments"}] = s["discrepancies"]
    put(ann, b, "payments", [{"P-4", %{"Date" => ago(1)}}])
    wait_for(fn -> discrepancies(ann, b) == [] end)
    assert {:ok, s} = Expectation.set(ann["id"], b, come.("refunds"))
    assert states(s) == %{"undated" => 1}
  end

  test "days as people write them", %{ann: ann} do
    day = fn words, order ->
      {:ok, %{"d" => d}} = DB.as(ann["id"], fn -> DB.one("select graphboard.day($1, $2) as d", [words, order]) end)
      d
    end

    assert day.("2026-12-23", nil) == ~D[2026-12-23]
    assert day.("2026-12-23 18:00:00", nil) == ~D[2026-12-23]
    assert day.("03/04/2026", nil) == nil
    assert day.("03/04/2026", "dmy") == ~D[2026-04-03]
    assert day.("3/4/26", "mdy") == ~D[2026-03-04]
    assert day.("29.02.2024", "dmy") == ~D[2024-02-29]

    for no <- ["29.02.2026", "31/04/2026", "12/13/2026", "2026-13-01", "0/1/2026", "soon", "20261223", "2026-12-233"],
        do: assert(day.(no, "dmy") == nil)
  end

  test "tried without keeping it, changed, and ended", %{ann: ann, board: b} do
    put(ann, b, "invoices", [{"I-1", %{"Issued" => ago(50)}}])
    assert {:ok, %{"things" => %{"late" => 1}}} = Expectation.set(ann["id"], b, paid(%{"try" => true}))
    assert {:ok, %{"expectations" => []}} = Expectation.standing(ann["id"], b)
    assert discrepancies(ann, b) == []

    {:ok, _} = Expectation.set(ann["id"], b, paid())
    assert {:ok, %{"things" => %{"late" => 0, "waiting" => 1}}} = Expectation.set(ann["id"], b, paid(%{"days" => 60}))
    assert discrepancies(ann, b) == []
    {:ok, _} = Expectation.set(ann["id"], b, paid())
    assert {:ok, %{"active" => false}} = Expectation.set(ann["id"], b, paid(%{"active" => false}))
    assert discrepancies(ann, b) == []

    for {bad, why} <- [
          {%{"days" => -1}, "`days`"},
          {%{"days" => "30"}, "`days`"},
          {%{"until" => %{"is" => ["x"]}}, "`until`"},
          {%{"until" => %{"property" => "x", "is" => []}}, "`until`"},
          {%{"of" => "Row"}, "`of`"},
          {%{"of" => %{"type" => "Row", "where" => ["x"]}}, "`where`"},
          {%{"dates" => "ymd"}, "`dates`"},
          {%{"from" => nil}, "`days` with `from`"},
          {%{"days" => nil}, "`days` with `from`"},
          {%{"from" => nil, "days" => nil, "until" => nil}, "`until`, or all"},
          {%{"from" => %{"link" => "part_of"}}, "`from`"},
          {%{"from" => %{"property" => "Status", "is" => ["x"]}}, "`from`"},
          {%{"of" => %{"type" => "Row", "key" => 7}}, "`key`"},
          {%{"name" => ""}, "a name"}
        ],
        do: assert({:error, said} = Expectation.set(ann["id"], b, paid(bad))) && assert(said =~ why)

    assert {:error, _} = Expectation.set(ann["id"], b, nil)
    assert {:error, _} = Expectation.set(ann["id"], b, paid(%{"of" => %{"type" => "Nonsense"}}))
    assert {:error, _} = Expectation.set(ann["id"], b, paid(%{"of" => %{"type" => "Nonsense"}, "try" => true}))
  end

  test "only for whoever may, and nobody's is checked with the rights of another", %{ann: ann, bob: bob, board: b, n: n} do
    put(ann, b, "invoices", [{"I-1", %{"Issued" => ago(50)}}])
    {:ok, _} = Expectation.set(ann["id"], b, paid())
    assert {:ok, %{"expectations" => []}} = Expectation.standing(bob["id"], b)
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    assert {:ok, %{"expectations" => [%{"discrepancies" => [_]}]}} = Expectation.standing(bob["id"], b)
    for more <- [%{}, %{"try" => true}], do: assert({:error, :forbidden} = Expectation.set(bob["id"], b, paid(more)))

    Access.grant(ann["id"], "anns#{n}", bob["name"], "write")

    as_ann =
      "insert into graphboard.expectation (board, name, type, start, days, done, by) values ($1::text::uuid, 'x', 'Row', '{}', 1, '{}', $2::text::uuid)"

    assert {:error, :forbidden} = DB.as(bob["id"], fn -> DB.all(as_ann, [b, ann["id"]]) end)

    assert {:error, :forbidden} =
             DB.as(bob["id"], fn ->
               DB.all("update graphboard.expectation set days = 1 where board = $1::text::uuid returning id", [b])
             end)

    # when he changes it, it is his
    {:ok, _} = Expectation.set(bob["id"], b, paid(%{"days" => 20}))

    by = fn ->
      {:ok, %{"by" => by}} =
        DB.as(ann["id"], fn -> DB.one("select by from graphboard.expectation where board = $1::text::uuid", [b]) end)

      by
    end

    assert by.() == bob["id"]

    # and when he may no longer write, it says so
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    put(ann, b, "invoices", [{"I-2", %{"Issued" => ago(50)}}])

    ExUnit.CaptureLog.capture_log(fn ->
      wait_for(fn ->
        match?(
          {:ok, %{"expectations" => [%{"error" => "whoever made it may no longer write" <> _}]}},
          Expectation.standing(ann["id"], b)
        )
      end)
    end)
  end
end

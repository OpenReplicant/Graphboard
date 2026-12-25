defmodule Graphboard.ToDoTest do
  # a project's list of what is to be done, which an agent proposes to and a person says yes to
  use Graphboard.Case, async: true
  alias Graphboard.{Action, Expectation}

  setup %{ann: ann, owner: owner, board: b, n: n} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [%{"type" => "Project", "key" => "cascode", "name" => "Cascode"}]})
    {:ok, bot} = Access.principal(owner, "manager#{n}", "agent")
    Access.grant(ann["id"], "anns#{n}", bot["name"], "read")

    for name <- ["add a to-do", "say how it stands", "change its day", "assign it"],
        do: {:ok, _} = Action.allow(ann["id"], b, name, %{"propose" => "read"})

    %{bot: bot}
  end

  defp add(who, b, inputs),
    do: Action.act(who["id"], b, %{"action" => "add a to-do", "thing" => ["Project", "cascode"], "inputs" => inputs})

  defp todo(who, b, action, what, inputs),
    do: Action.act(who["id"], b, %{"action" => action, "thing" => ["Todo", "cascode: " <> what], "inputs" => inputs})

  defp about(who, b, key) do
    {:ok, %{"text" => text}} = Graph.view(who["id"], "about", %{"ids" => [id(who, b, key)]})
    text
  end

  test "an agent proposes, a person says yes, and it is on the project's list", %{ann: ann, bot: bot, board: b} do
    what = "merge the pull request"
    {:ok, %{"state" => "proposed", "id" => act}} = add(bot, b, %{"what" => what, "why" => "its checks passed"})
    # it is there only after the yes, and is not proposed twice
    refute about(ann, b, "cascode") =~ "part_of"
    assert {:error, why} = add(bot, b, %{"what" => "Merge the pull request"})
    assert why =~ "proposed already"
    {:ok, _} = Action.decide(ann["id"], act, true)
    assert about(ann, b, "cascode") =~ what
    text = about(ann, b, "cascode: " <> what)
    assert text =~ "needs action" and text =~ "its checks passed"

    {:ok, %{"state" => "done"}} = todo(ann, b, "assign it", what, %{"who" => "Ann"})

    {:ok, %{"state" => "done"}} =
      todo(ann, b, "say how it stands", what, %{"status" => "completed", "note" => "merged"})

    assert about(ann, b, "cascode: " <> what) =~ "- now Status: completed"
    assert {:error, "that is so already"} = todo(bot, b, "say how it stands", what, %{"status" => "completed"})
    assert {:error, _} = todo(ann, b, "say how it stands", what, %{"status" => "nearly"})
  end

  test "one whose day is over is late, one without a day or that is done is not", %{ann: ann, board: b} do
    today = Date.utc_today()
    due = fn n -> today |> Date.add(n) |> Date.to_iso8601() end

    {:ok, _} =
      Expectation.set(ann["id"], b, %{
        "name" => "done by its day",
        "of" => %{"type" => "Todo"},
        "from" => "Due",
        "days" => 0,
        "until" => %{"property" => "Status", "is" => ["completed", "cancelled"]}
      })

    for {what, day} <- [{"one", 3}, {"two", 3}, {"three", 20}, {"four", nil}],
        do: {:ok, _} = add(ann, b, if(day, do: %{"what" => what, "due" => due.(day)}, else: %{"what" => what}))

    {:ok, _} = todo(ann, b, "say how it stands", "two", %{"status" => "completed"})
    late = fn day -> late(ann, b, Date.add(today, day)) end
    assert late.(2) == []
    assert late.(5) == ["one"]
    {:ok, _} = todo(ann, b, "change its day", "one", %{"due" => due.(8)})
    assert late.(5) == []
    assert late.(10) == ["one"]
  end

  defp late(who, b, day) do
    {:ok, %{"expectations" => [%{"things" => %{"late" => n}, "discrepancies" => late}]}} =
      Expectation.standing(who["id"], b, "done by its day", day)

    assert length(late) == n
    for d <- late, do: d["name"]
  end
end

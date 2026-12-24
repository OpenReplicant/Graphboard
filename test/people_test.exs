defmodule Graphboard.PeopleTest do
  use Graphboard.Case, async: true
  alias Graphboard.Action

  # a person, their assistant, which may only read, and the action turned on so that it may propose
  setup %{ann: ann, owner: owner, board: b, n: n} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [%{"type" => "Person", "key" => "ann", "name" => "Ann"}]})
    {:ok, bot} = Access.principal(owner, "assistant#{n}", "agent")
    Access.grant(ann["id"], "anns#{n}", bot["name"], "read")
    {:ok, _} = Action.allow(ann["id"], b, "note about them", %{"propose" => "read"})
    %{bot: bot}
  end

  defp note(who, b, what, value, more \\ %{}) do
    inputs = Map.merge(%{"what" => what, "value" => value, "heard" => "said"}, more)
    Action.act(who["id"], b, %{"action" => "note about them", "thing" => ["Person", "ann"], "inputs" => inputs})
  end

  defp known(who, b) do
    {:ok, %{"text" => text}} = Graph.view(who["id"], "about", %{"ids" => [id(who, b, "ann")]})
    for [_, what, value] <- Regex.scan(~r/^- now (.+?): (.+?), since/m, text), into: %{}, do: {what, value}
  end

  test "what an assistant notes of a person is known once they say yes, several at a time, and the last word counts", %{
    ann: ann,
    bot: bot,
    board: b
  } do
    {:ok, %{"state" => "proposed", "id" => one}} = note(bot, b, "prefers answers", "short")
    {:ok, %{"state" => "proposed", "id" => two}} = note(bot, b, "is called", "Annie", %{"heard" => "inferred"})
    assert {:error, "that is proposed already" <> _} = note(bot, b, "prefers answers", " Short ")
    assert known(ann, b) == %{}

    {:ok, _} = Action.decide(ann["id"], one, true)
    {:ok, _} = Action.decide(ann["id"], two, true, %{"inputs" => %{"value" => "Ann, never Annie"}})
    assert known(bot, b) == %{"prefers answers" => "short", "is called" => "Ann, never Annie"}
    assert {:error, "that is so already"} = note(bot, b, "prefers answers", "short")

    # she says it herself, and it is so at once
    {:ok, %{"state" => "done"}} = note(ann, b, "prefers answers", "long")
    assert known(bot, b)["prefers answers"] == "long"
  end

  test "a guess that was refused is not made again, but may be said", %{ann: ann, bot: bot, board: b} do
    guess = %{"heard" => "inferred"}
    {:ok, %{"id" => id}} = note(bot, b, "prefers mornings", "yes", guess)
    {:ok, _} = Action.decide(ann["id"], id, false)

    assert {:error, "that was proposed before, and the answer was no"} =
             note(bot, b, "prefers mornings", "yes", Map.put(guess, "from", "today"))

    assert {:ok, %{"state" => "proposed"}} = note(bot, b, "prefers mornings", "yes")
  end

  test "who may propose is told what waits and what was refused", %{ann: ann, bot: bot, board: b} do
    told = fn who, more ->
      {:ok, %{"text" => text}} = Graph.view(who["id"], "about", Map.merge(%{"ids" => [id(who, b, "ann")]}, more))
      text
    end

    {:ok, _} = note(bot, b, "prefers answers", "short")
    {:ok, %{"id" => id}} = note(bot, b, "prefers mornings", "yes")
    {:ok, _} = Action.decide(ann["id"], id, false)
    {:ok, _} = note(ann, b, "is called", "Annie")

    text = told.(bot, %{"actions" => true})

    assert text =~
             ~s(- proposed already, and waits for a yes: "note about them", heard: said; value: short; what: prefers answers)

    assert text =~
             ~s(- proposed before, and refused: "note about them", heard: said; value: yes; what: prefers mornings)

    # what is so is told as such
    refute text =~ "value: Annie"
    assert text =~ "- now is called: Annie"
    refute told.(bot, %{}) =~ "proposed"
  end

  test "what is too long is told when it is proposed", %{bot: bot, board: b} do
    assert {:error, why} = note(bot, b, "prefers", String.duplicate("a", 201))
    assert why =~ "value is a text of at most 200 characters"
  end

  test "one thing about a person can be forgotten, with what was proposed and done, and the rest stays", %{
    ann: ann,
    bot: bot,
    board: b,
    n: n
  } do
    for value <- ["Leeds", "York"], do: {:ok, _} = note(ann, b, "lives in", value)
    {:ok, _} = note(ann, b, "prefers answers", "short")
    {:ok, _} = note(bot, b, "lives in", "Hull")
    what = %{"properties" => [["Person", "ann", "lives in"]]}
    assert {:error, :forbidden} = Graph.forget(bot["id"], "anns#{n}", what)
    assert {:ok, %{"properties" => 5}} = Graph.forget(ann["id"], "anns#{n}", what)
    assert known(ann, b) == %{"prefers answers" => "short"}

    {:ok, left} =
      DB.as(ann["id"], fn ->
        DB.all(
          """
          select t::text as t from graphboard.act t union all select t::text from graphboard.node t union all select t::text from graphboard.observation t
          union all select t::text from graphboard.change t
          """,
          []
        )
      end)

    text = Enum.map_join(left, "\n", & &1["t"])
    for place <- ~w(Leeds York Hull), do: refute(text =~ place)
    assert text =~ "prefers answers"
  end

  test "who may not write there forgets nothing", %{ann: ann, board: b, bot: bot} do
    {:ok, _} = note(ann, b, "lives in", "York")
    ann_id = id(ann, b, "ann")
    sql = "select graphboard.forget_property($1::text::uuid, $2::text::uuid, 'lives in') as n"
    assert {:error, :forbidden} = DB.as(bot["id"], fn -> DB.one(sql, [b, ann_id]) end)
    assert known(ann, b) == %{"lives in" => "York"}
  end
end

defmodule Graphboard.AttackAloneTest do
  @moduledoc "An attack that is timed. It runs alone: the change stream also waits for what other tests are writing."
  use Graphboard.Case, async: false

  test "one person's questions leave room for everybody else, for signing in and for the change stream", %{
    ann: ann,
    bob: bob,
    bobs: bobs
  } do
    stream = Process.whereis(Changes)
    slow = for _ <- 1..12, do: Task.async(fn -> DB.as(ann["id"], fn -> DB.all("select pg_sleep(3)") && :ok end) end)
    Process.sleep(100)
    Changes.subscribe(bobs)

    {took, _} =
      :timer.tc(fn ->
        assert %{"name" => _} = Access.me(bob["id"])
        assert {:ok, _} = Graphboard.SignIn.sign_in(bob["name"], bob["key"])
        assert {:ok, _} = Graph.add(bob["id"], bobs, %{"nodes" => [thing("quick")]})
        assert_receive {Changes, ^bobs, [_]}, 2_900
      end)

    # before the first of hers has ended
    assert took < 2_900_000
    # hers are answered too, in turn
    assert Enum.all?(Task.await_many(slow, 15_000), &(&1 == {:ok, :ok}))
    assert Process.whereis(Changes) == stream
  end
end

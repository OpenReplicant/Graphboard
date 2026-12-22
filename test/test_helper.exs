ExUnit.start()

defmodule Graphboard.Case do
  @moduledoc "Tests run against the database that `test.sh` starts, each with people and boards of its own, so all at once."
  use ExUnit.CaseTemplate
  alias Graphboard.{Access, DB}

  using do
    quote do
      import Graphboard.Case
      alias Graphboard.{Access, Changes, DB, Graph}
    end
  end

  setup do
    owner = Access.whose(System.fetch_env!("GRAPHBOARD_OWNER_KEY"))
    n = System.unique_integer([:positive])
    {:ok, ann} = Access.principal(owner, "ann#{n}", "person")
    {:ok, bob} = Access.principal(owner, "bob#{n}", "person")
    {:ok, board} = Access.board(ann["id"], "anns#{n}")
    {:ok, bobs} = Access.board(bob["id"], "bobs#{n}")
    %{owner: owner, ann: ann, bob: bob, board: board, bobs: bobs, n: n}
  end

  def thing(key, more \\ %{}), do: Map.merge(%{"type" => "Thing", "key" => key, "name" => key}, more)
  def link(a, relation, b), do: %{"source" => ["Thing", a], "relation" => relation, "target" => ["Thing", b]}

  @doc "A browser that `who` signed in with, by their key."
  def browser(who) do
    import Phoenix.ConnTest

    conn =
      dispatch(build_conn(), Graphboard.Web.Endpoint, :post, "/sign-in", %{name: who["name"], password: who["key"]})

    302 = conn.status
    conn
  end

  def id(who, board, key) do
    {:ok, row} =
      DB.as(who["id"], fn ->
        DB.one("select id from graphboard.node where board = $1::text::uuid and key = $2", [board, key])
      end)

    row && row["id"]
  end
end

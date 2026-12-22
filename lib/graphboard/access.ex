defmodule Graphboard.Access do
  @moduledoc "Who there is, their keys, and what they may see: principals, roles, boards and who has which access to them."
  alias Graphboard.DB

  @doc "The id of whoever holds `key`, or `nil`. A key is long and random, so its hash needs no salt."
  def whose(key) when is_binary(key) do
    case DB.system("select graphboard.whose($1) as id", [hash(key)]) do
      [%{"id" => id}] -> id
    end
  end

  def hash(key), do: :crypto.hash(:sha256, key)

  def me(id),
    do:
      ok(
        DB.as(id, fn -> DB.one("select id, name, kind, admin from graphboard.principal where id = graphboard.me()") end)
      )

  @doc "A new person, agent or role, and its key, which is shown this once. A role has none."
  def principal(by, name, kind \\ "agent") do
    key = if kind != "role", do: "gb_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
    sql = "insert into graphboard.principal (name, kind, key_hash) values ($1, $2, $3) returning id, name, kind"
    with {:ok, p} <- DB.as(by, fn -> DB.one(sql, [name, kind, key && hash(key)]) end), do: {:ok, Map.put(p, "key", key)}
  end

  def join(by, principal, role),
    do:
      DB.as(by, fn ->
        DB.all(
          "insert into graphboard.member (principal, role) values ($1::text::uuid, $2::text::uuid) on conflict do nothing",
          [principal, role]
        ) && :ok
      end)

  def boards(by) do
    ok(
      DB.as(by, fn ->
        DB.all("""
        select d.id, d.name, d.about, p.name as owner, d.id in (select graphboard.may(2)) as write, d.id in (select graphboard.may(3)) as manage,
               (select count(*) from graphboard.node n where n.board = d.id) as nodes
          from graphboard.board d join graphboard.principal p on p.id = d.owner order by d.name
        """)
      end)
    )
  end

  @doc "The board called `name`, made if there is none."
  def board(by, name, about \\ "") do
    DB.as(by, fn ->
      DB.one("select id from graphboard.board where name = $1", [name]) ||
        DB.one("insert into graphboard.board (name, about, owner) values ($1, $2, graphboard.me()) returning id", [
          name,
          about
        ])
    end)
    |> case do
      {:ok, %{"id" => id}} -> {:ok, id}
      error -> error
    end
  end

  @doc "Gives `principal` (a name) access to a board (a name): `read`, `write`, `manage`, or `nil` for none."
  def grant(by, board, principal, level) do
    DB.as(by, fn ->
      ids =
        DB.one(
          "select (select id from graphboard.board where name = $1) as d, (select id from graphboard.principal where name = $2) as p",
          [board, principal]
        )

      cond do
        ids["d"] == nil or ids["p"] == nil ->
          {:error, :not_found}

        DB.one("select 1 as ok where $1::text::uuid in (select graphboard.may(3))", [ids["d"]]) == nil ->
          {:error, :forbidden}

        level == nil ->
          DB.all("delete from graphboard.access where board = $1::text::uuid and principal = $2::text::uuid", [
            ids["d"],
            ids["p"]
          ]) && :ok

        true ->
          DB.all(
            "insert into graphboard.access values ($1::text::uuid, $2::text::uuid, $3) on conflict (board, principal) do update set level = excluded.level",
            [ids["d"], ids["p"], level]
          ) && :ok
      end
    end)
  end

  defp ok({:ok, value}), do: value
end

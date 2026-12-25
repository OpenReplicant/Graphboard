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
    key = if kind != "role", do: fresh_key()
    sql = "insert into graphboard.principal (name, kind, key_hash) values ($1, $2, $3) returning id, name, kind"
    with {:ok, p} <- DB.as(by, fn -> DB.one(sql, [name, kind, key && hash(key)]) end), do: {:ok, Map.put(p, "key", key)}
  end

  @doc "A new key for somebody, which is shown this once. Their old key, their password and their sessions stop."
  def new_key(by, id) do
    key = fresh_key()

    sql =
      "update graphboard.principal set key_hash = $2 where id = $1::text::uuid and kind <> 'role' returning id, name"

    with {:ok, p} <- DB.as(by, fn -> DB.one(sql, [id, hash(key)]) || {:error, :forbidden} end),
         do: {:ok, Map.put(p, "key", key)}
  end

  @doc "Removes somebody, or a role. The boards they own go to whoever removes them; what they wrote stays."
  def remove(by, by), do: {:error, "nobody removes themselves"}

  def remove(by, id) do
    DB.as(by, fn ->
      DB.all("update graphboard.board set owner = graphboard.me() where owner = $1::text::uuid", [id])
      # row security leaves nothing to delete for whoever may not
      (DB.one("delete from graphboard.principal where id = $1::text::uuid returning id", [id]) && :ok) ||
        {:error, :forbidden}
    end)
  end

  @doc "Everybody there is, and the ids of the roles they have, as far as `by` may see those."
  def principals(by) do
    ok(
      DB.as(by, fn ->
        DB.all("""
        select p.id, p.name, p.kind, p.admin,
               array(select m.role::text from graphboard.member m where m.principal = p.id) as roles
          from graphboard.principal p order by p.kind = 'role', p.name
        """)
      end)
    )
  end

  @doc "Who has been given which access to the boards that `by` manages, by the name of the board."
  def grants(by) do
    ok(
      DB.as(by, fn ->
        DB.all("""
        select b.name as board, p.name, a.level from graphboard.access a join graphboard.board b on b.id = a.board
          join graphboard.principal p on p.id = a.principal where a.board in (select graphboard.may(3)) order by p.name
        """)
      end)
    )
    |> Enum.group_by(& &1["board"])
  end

  @doc "Where `by` is signed in, the latest first."
  def sessions(by) do
    ok(
      DB.as(by, fn ->
        DB.all(
          "select id, device, created_at, seen_at, ends_at from graphboard.session where ends_at > now() order by created_at desc"
        )
      end)
    )
  end

  def end_session(by, id) do
    DB.as(by, fn ->
      (DB.one("delete from graphboard.session where id = $1::text::uuid returning id", [id]) && :ok) ||
        {:error, :not_found}
    end)
  end

  def join(by, principal, role),
    do:
      DB.as(by, fn ->
        DB.all(
          "insert into graphboard.member (principal, role) values ($1::text::uuid, $2::text::uuid) on conflict do nothing",
          [principal, role]
        ) && :ok
      end)

  def leave(by, principal, role) do
    DB.as(by, fn ->
      sql =
        "delete from graphboard.member where principal = $1::text::uuid and role = $2::text::uuid returning principal"

      (DB.one(sql, [principal, role]) && :ok) || {:error, :forbidden}
    end)
  end

  def boards(by) do
    ok(
      DB.as(by, fn ->
        DB.all("""
        select d.id, d.name, d.about, d.visibility, p.name as owner, d.id in (select graphboard.may(2)) as write, d.id in (select graphboard.may(3)) as manage,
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

  @doc """
  Says for whom a board (a name) is, in a word: `private`, as each is at first, `public`, or any other. Only its owner or an admin may, and only a
  person. It changes nobody's access: it is what `:visibility` asks for in `Graphboard.Graph.recall/3`, `view/3` and `picture/2`.
  """
  def visible(by, board, word) do
    word = word |> to_string() |> String.trim() |> String.downcase()

    DB.as(by, fn ->
      found =
        DB.one(
          "select id, owner = graphboard.me() or graphboard.is_admin() as mine from graphboard.board where name = $1",
          [board]
        )

      cond do
        found == nil ->
          {:error, :not_found}

        not found["mine"] ->
          {:error, :forbidden}

        not (word =~ ~r/\A[a-z0-9]([a-z0-9 _-]{0,38}[a-z0-9])?\z/) ->
          {:error, "for whom a board is, is said with at most 40 letters, digits, spaces, - and _"}

        true ->
          DB.all("update graphboard.board set visibility = $2 where id = $1::text::uuid", [found["id"], word]) && :ok
      end
    end)
  end

  @doc false
  # Inside `DB.as/2`: the names of the boards to look at, of those named (`nil` for all) the ones of these words (`nil` for any)
  def among(boards, nil), do: boards

  def among(boards, words) do
    sql =
      "select name from graphboard.board where visibility = any($1) and ($2::text[] is null or name = any($2))"

    sql |> DB.all([words, boards]) |> Enum.map(& &1["name"])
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

  defp fresh_key, do: "gb_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

  defp ok({:ok, value}), do: value
  defp ok({:error, why}), do: raise("no answer: #{inspect(why)}")
end

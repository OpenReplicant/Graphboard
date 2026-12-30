defmodule Graphboard.Step do
  @moduledoc """
  A step follows the change stream, looks at the changes it wants, and writes back to the graph in the shape that
  `Graphboard.Graph.add/3` takes. What it writes is a change too, which the next step may want: so there are no pipelines to
  define, and a step can be added, replaced or turned off alone. `docs/steps.md` says how to write one, in any language.

  Here is what a step is, and how an admin manages them. `Graphboard.Step.Runner` runs them. A step is a module with this
  behaviour that is named in `built_in/0`, or a URL (`Graphboard.Step.Remote`).

  **A step may be given the same change twice**, after a crash or a restart, so it must be safe to repeat. `add` is.
  """
  alias Graphboard.{DB, Embedder, Policy}
  alias Graphboard.Step.Runner

  @doc "The changes it wants unless its row says otherwise: `%{\"what\" => [...], \"op\" => [...], \"type\" => [...]}`. What is left out may be anything."
  @callback wants() :: map

  @doc """
  Handles changes of one board, oldest first; each has the form that `Graphboard.Changes.since/3` gives, and one of a document has its
  `"passages"` (`"id"`, `"n"`, `"head"`, `"text"`) as they are now. `step` has its `"name"`, its `"principal"`, and the `"board"`
  and `"board_name"`. `{:add, what}` adds to that board. After `{:error, why}` the same changes come again, later.
  """
  @callback run(changes :: [map], step :: map) :: :ok | {:add, map} | {:error, term}

  @ops ~w(added changed removed)
  @whats ~w(node edge document)

  @doc "The built-in steps that can run here, by name."
  def built_in do
    for {name, module, true} <- [
          {"embed", Graphboard.Step.Embed, Embedder.url() != nil},
          {"extract", Graphboard.Step.Extract, Graphboard.Step.Extract.settings() != nil},
          {"wikipedia", Graphboard.Step.Wikipedia, Graphboard.Step.Wikipedia.settings() != nil}
        ],
        into: %{},
        do: {name, module}
  end

  @doc "The module for what a step `runs`, or `nil`."
  def module(runs), do: if(url?(runs), do: Graphboard.Step.Remote, else: built_in()[runs])

  @doc "The steps, for an admin; `\"read\"` has each board that the step may read, how many changes there it has yet to look at, and how often in a row it has `\"failed\"` there."
  def list(by) do
    DB.as(by, fn ->
      DB.all("""
      select s.name, s.runs, s.key_from, b.name as board, s.wants, s.policy, s.active, s.handled, s.added, coalesce(w.failed, 0) as failed, w.error, w.error_at, w.retry_at, s.ran_at,
             (select coalesce(jsonb_agg(jsonb_build_object('board', d.name, 'level', a.level, 'failed', coalesce(r.failed, 0), 'unread',
                       (select count(*) from graphboard.change c where c.board = d.id
                         and (r.tx is null or (c.tx, c.seq) > (r.tx, r.seq)))) order by d.name), '[]')
                from (select board, (array['read', 'write', 'manage'])[max(array_position(array['read', 'write', 'manage'], level))] as level
                        from graphboard.access where principal = s.principal
                          or principal in (select role from graphboard.member where principal = s.principal) group by board) a
                join graphboard.board d on d.id = a.board left join graphboard.step_at r on r.step = s.name and r.board = a.board
               where s.board is null or s.board = a.board) as read
        from graphboard.step s left join graphboard.board b on b.id = s.board
        -- the board where it goes worst
        left join lateral (select * from graphboard.step_at x where x.step = s.name and x.error is not null order by x.failed desc, x.error_at desc limit 1) w on true
       order by s.name
      """)
    end)
  end

  @doc """
  A new step, with a principal of the same name: `"name"`, `"runs"` (a built-in or a URL), and if need be `"wants"`, `"board"` (the name of
  the only one it is for), `"key_from"` and `"active"`. Give it access as anyone else (`Graphboard.Access.grant/4`): `write` to add.
  """
  def add(by, given) do
    with {:ok, given} <- check(Map.merge(%{"name" => nil, "runs" => nil}, given)),
         nil <- fits(given["runs"], given["policy"]) do
      wants = given["wants"] || if(given["policy"], do: %{}, else: module(given["runs"]).wants())

      DB.as(by, fn ->
        with {:ok, board} <- board(given["board"]) do
          %{"id" => id} =
            DB.one("insert into graphboard.principal (name, kind) values ($1, 'agent') returning id", [given["name"]])

          DB.one(
            """
            insert into graphboard.step (name, principal, runs, key_from, board, wants, active, policy)
            values ($1, $2::text::uuid, $3, $4, $5::text::uuid, $6, $7, $8) returning name, runs, wants, active
            """,
            [
              given["name"],
              id,
              given["runs"],
              given["key_from"],
              board,
              wants,
              Map.get(given, "active", true),
              given["policy"]
            ]
          )
        end
      end)
      |> told(given["name"])
    else
      {:error, why} -> {:error, why}
      why -> {:error, why}
    end
  end

  @doc "Changes what is given of `\"runs\"`, `\"wants\"`, `\"board\"`, `\"key_from\"` and `\"active\"`. It goes on from where it was, and at once if it was waiting after an error."
  def change(by, name, given) do
    given = Map.take(given, ~w(runs wants board key_from active policy))

    with {:ok, given} <- check(given) do
      DB.as(by, fn ->
        with {:ok, board} <- board(given["board"]) do
          # `step` before `step_at`, as `step_done` does: the other way round the two would wait for each other
          changed =
            DB.one(
              """
              update graphboard.step set runs = coalesce($2, runs), wants = coalesce($3, wants), active = coalesce($4, active),
                     key_from = case when $5 then $6 else key_from end, board = case when $7 then $8::text::uuid else board end,
                     policy = coalesce($9, policy)
               where name = $1 returning name, runs, wants, active
              """,
              [name, given["runs"], given["wants"], given["active"], is_map_key(given, "key_from"), given["key_from"]] ++
                [is_map_key(given, "board"), board, given["policy"]]
            )

          DB.all("update graphboard.step_at set retry_at = null where step = $1", [name])
          changed || {:error, :not_found}
        end
      end)
      |> told(name)
    end
  end

  @doc "Starts it again from the beginning of the stream."
  def again(by, name) do
    DB.as(by, fn ->
      sql = "update graphboard.step set round = round + 1 where name = $1 returning name"

      if DB.one(sql, [name]),
        do: DB.all("delete from graphboard.step_at where step = $1", [name]) && :ok,
        else: {:error, :not_found}
    end)
    |> told(name)
  end

  @doc "Removes it and its principal. What it wrote stays."
  def remove(by, name) do
    DB.as(by, fn ->
      if DB.one("delete from graphboard.step where name = $1 returning name", [name]),
        do: :ok,
        else: {:error, :not_found}
    end)
  end

  defp told({:ok, _} = result, name), do: Runner.changed(name) && result
  defp told(error, _), do: error

  defp board(nil), do: {:ok, nil}

  defp board(name) do
    case DB.one("select id from graphboard.board where name = $1", [name]) do
      %{"id" => id} -> {:ok, id}
      nil -> {:error, "there is no board #{name}"}
    end
  end

  defp check(given) do
    Enum.find_value(given, {:ok, given}, fn {field, value} ->
      with why when is_binary(why) <- wrong(field, value), do: {:error, why}
    end)
  end

  defp wrong("name", name) do
    if not (is_binary(name) and name =~ ~r/\A[a-z0-9][a-z0-9_.-]{0,59}\z/),
      do: "a name is of small letters, digits, and _ . -"
  end

  defp wrong("runs", runs) do
    if not (is_binary(runs) and (runs == "board" or module(runs) != nil)),
      do:
        "what it runs is a URL (http or https, with no password in it) or one of: #{Enum.join(Map.keys(built_in()), ", ")}"
  end

  defp wrong("policy", nil), do: nil
  defp wrong("policy", policy), do: Policy.wrong(policy)
  defp wrong("wants", nil), do: nil

  defp wrong("wants", wants) do
    good? =
      is_map(wants) and
        Enum.all?(wants, fn
          {"what", list} -> is_list(list) and list -- @whats == []
          {"op", list} -> is_list(list) and list -- @ops == []
          {"type", list} -> is_list(list) and Enum.all?(list, &is_binary/1)
          _ -> false
        end)

    if not good?, do: "wants takes lists: what (#{Enum.join(@whats, ", ")}), op (#{Enum.join(@ops, ", ")}), type"
  end

  defp wrong("key_from", from) do
    if not (is_nil(from) or (is_binary(from) and from =~ ~r/\AGRAPHBOARD_STEP_[A-Z0-9_]+\z/)),
      do: "key_from is the name of an environment variable that begins with GRAPHBOARD_STEP_"
  end

  defp wrong("board", board), do: if(not (is_nil(board) or is_binary(board)), do: "a board is given by its name")
  defp wrong("active", active), do: if(not is_boolean(active), do: "active is true or false")
  defp wrong(_, _), do: nil

  # with a policy it is where its messages go
  defp fits(runs, nil), do: if(runs == "board", do: "only a policy runs `board`")

  defp fits(runs, _),
    do: if(runs != "board" and not url?(runs), do: "with a policy it runs `board`, or a URL that is sent the messages")

  defp url?(text) do
    match?(
      {:ok, %URI{scheme: s, host: h, userinfo: nil}} when s in ["http", "https"] and h not in [nil, ""],
      URI.new(text)
    )
  end
end

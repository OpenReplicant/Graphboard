defmodule Graphboard.DB.UUID do
  @moduledoc false
  # An id is text in this program, and 16 bytes on the way to and from Postgres. Which bytes are one is said by the column's type: by
  # chance some look like text.
  use Postgrex.BinaryExtension, send: "uuid_send"

  def encode(_) do
    quote location: :keep do
      <<_::288>> = id -> [<<16::signed-32>> | id |> String.replace("-", "") |> Base.decode16!(case: :mixed)]
    end
  end

  def decode(_) do
    quote location: :keep do
      <<16::signed-32, id::binary-16>> -> unquote(__MODULE__).text(id)
    end
  end

  def text(<<a::binary-4, b::binary-2, c::binary-2, d::binary-2, e::binary-6>>),
    do: Enum.map_join([a, b, c, d, e], "-", &Base.encode16(&1, case: :lower))
end

# with Elixir's own JSON, whatever the program that this runs in has set for Postgrex
Postgrex.Types.define(Graphboard.DB.Types, [Graphboard.DB.UUID], json: JSON)

defmodule Graphboard.DB do
  @moduledoc """
  The one way to Postgres. `as/2` runs a function for a principal: in a transaction, as the role `graphboard_app`, with
  `graphboard.principal` set, so row security (`priv/sql/001_core.sql`) decides what it sees and may change. Nothing above
  this checks permissions a second time, and nothing above it can forget to.

  The login in `:url` (`GRAPHBOARD_DATABASE_URL`), a superuser, is used only at the start: for the files of `priv/sql` that this database
  has not had, run in order, all in a transaction, and to give `graphboard_server` its password. All else is over that login, which by
  itself may do no more than `priv/sql/004_sign_in.sql` says.
  """
  use Supervisor
  require Logger

  # what is asked for principals; what the server itself needs, which must not wait behind them; and signing in, where a password is
  # slow to check on purpose and anybody may try, so that only others who sign in wait behind that
  @pool __MODULE__.Pool
  @own __MODULE__.Own
  @door __MODULE__.Door
  @sizes [{@pool, 8}, {@own, 3}, {@door, 2}]
  # half, so that one who asks much at once leaves room for the others
  @each 4
  @turns __MODULE__.Turns
  @login "graphboard_server"

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    # `:url` and `:key` are functions, called here, so that the reports of this supervisor do not show what they return
    conn = connection(opts[:url].())
    key = opts[:key] && opts[:key].()
    # made from the superuser's, so that several servers agree on it and there is no other secret to keep
    password = :crypto.mac(:hmac, :sha256, conn[:password], @login) |> Base.encode16(case: :lower)
    migrate(conn, opts[:owner], key && Graphboard.Access.hash(key), password)
    # the same for these two: each connection asks for its password as it is made
    conn = Keyword.delete(conn, :password)
    conn = Keyword.merge(conn, username: @login, configure: &Keyword.put(&1, :password, password))

    Supervisor.init(
      [
        {Registry, keys: :unique, name: @turns},
        %{
          id: :notify,
          start: {Postgrex.Notifications, :start_link, [conn ++ [name: Graphboard.DB.Notify, auto_reconnect: true]]}
        }
      ] ++
        for(
          {name, size} <- @sizes,
          # all queries are short: to compile one takes a hundred times as long as to run it
          do:
            Supervisor.child_spec({Postgrex, conn ++ [name: name, pool_size: size, parameters: [jit: "off"]]}, id: name)
        ),
      strategy: :one_for_one
    )
  end

  @doc """
  Runs `fun` for principal `id`, all or nothing: `{:ok, result}` or `{:error, reason}`. It has `ms` for all of it. One principal has 4 of these at
  once, and more wait their turn, for as long; then the reason is `:busy`.
  """
  def as(id, fun, ms \\ 15_000) when is_binary(id) do
    case turn({:ask, id}, @each, ms) do
      nil ->
        {:error, :busy}

      turn ->
        try do
          transaction(id, fun, ms)
        after
          Registry.unregister(@turns, turn)
        end
    end
  end

  @doc "One of `most` places for what `key` names, or `nil` if none comes free in `ms`. The process that took it has it until it ends."
  def turn(key, most, ms) do
    case Enum.find(1..most, &match?({:ok, _}, Registry.register(@turns, {key, &1}, nil))) do
      nil when ms <= 0 -> nil
      nil -> Process.sleep(20) && turn(key, most, ms - 20)
      n -> {key, n}
    end
  end

  defp transaction(id, fun, ms) do
    Postgrex.transaction(
      @pool,
      fn conn ->
        Postgrex.query!(
          conn,
          "select set_config('graphboard.principal', $1, true), set_config('role', 'graphboard_app', true)",
          [id]
        )

        Process.put(@pool, conn)

        try do
          case fun.() do
            {:error, reason} -> Postgrex.rollback(conn, reason)
            result -> result
          end
        after
          Process.delete(@pool)
        end
      end,
      timeout: ms
    )
  rescue
    e in Postgrex.Error -> {:error, reason(e)}
  end

  @doc "Rows as maps, inside `as/2`."
  def all(sql, params \\ []) do
    conn = Process.get(@pool) || raise "a query outside Graphboard.DB.as/2"
    query(conn, sql, params)
  end

  def one(sql, params \\ []), do: sql |> all(params) |> List.first()

  @doc "For this program itself, not for a principal, as `graphboard_server`: whose a key or session is, the change stream and pgGraph's index."
  def system(sql, params \\ []), do: query(@own, sql, params)

  @doc "As `system/2`, for what checks a password."
  def door(sql, params), do: query(@door, sql, params)

  defp query(conn, sql, params) do
    %{columns: columns, rows: rows} = Postgrex.query!(conn, sql, params)
    for row <- rows || [], do: columns |> Enum.zip(row) |> Map.new()
  end

  defp reason(%{postgres: %{code: :insufficient_privilege}}), do: :forbidden
  defp reason(%{postgres: %{message: message}}), do: message
  defp reason(e), do: Exception.message(e)

  # what is wrong with it is said without it, since it holds a password
  defp connection(url) do
    with %URI{scheme: "postgres" <> _, host: host, userinfo: who, path: "/" <> database} = uri when is_binary(who) <-
           URI.parse(to_string(url)),
         [user, password] <- String.split(who, ":", parts: 2) do
      [
        hostname: host,
        port: uri.port || 5432,
        username: URI.decode(user),
        password: URI.decode(password),
        database: database,
        types: Graphboard.DB.Types
      ]
    else
      _ -> raise ArgumentError, "the database's address is not postgres://USER:PASSWORD@HOST/DATABASE"
    end
  end

  defp migrate(conn, owner, key, password) do
    {:ok, pid} = Postgrex.start_link(conn ++ [pool_size: 1])

    # one at a time, if two start together
    {:ok, _} =
      Postgrex.transaction(
        pid,
        fn c ->
          Postgrex.query!(c, "select pg_advisory_xact_lock(727274)", [])

          Postgrex.query!(
            c,
            "create table if not exists public.graphboard_files (name text primary key, at timestamptz default now())",
            []
          )

          %{rows: had} = Postgrex.query!(c, "select name from public.graphboard_files", [])

          for file <- :graphboard |> Application.app_dir("priv/sql") |> File.ls!() |> Enum.sort(), [file] not in had do
            :graphboard
            |> Application.app_dir("priv/sql/#{file}")
            |> File.read!()
            |> statements()
            |> Enum.each(&Postgrex.query!(c, &1, []))

            Postgrex.query!(c, "insert into public.graphboard_files (name) values ($1)", [file])
            Logger.info("database: #{file}")
          end

          %{rows: [[again]]} = Postgrex.query!(c, "select graphboard.index_registered()", [])
          if again, do: Logger.info("database: restored from a dump, so pgGraph's index is registered again")

          %{rows: [[again]]} = Postgrex.query!(c, "select graphboard.changes_renumbered()", [])
          if again, do: Logger.info("database: restored into a new server, so the changes are numbered again")

          if key do
            Postgrex.query!(
              c,
              "insert into graphboard.principal (name, admin, key_hash) values ($1, true, $2) on conflict (name) do update set admin = true, key_hash = excluded.key_hash",
              [owner, key]
            )
          end

          # the password itself is not sent, since Postgres may log this
          Postgrex.query!(c, "alter role #{@login} login password '#{verifier(password)}'", [])
        end,
        timeout: 60_000
      )

    GenServer.stop(pid)
  end

  # what Postgres keeps of a password (SCRAM-SHA-256, RFC 5803)
  defp verifier(password) do
    salt = :crypto.strong_rand_bytes(16)
    salted = :crypto.pbkdf2_hmac(:sha256, password, salt, 4096, 32)
    stored = :crypto.hash(:sha256, :crypto.mac(:hmac, :sha256, salted, "Client Key"))
    server = :crypto.mac(:hmac, :sha256, salted, "Server Key")
    "SCRAM-SHA-256$4096:#{Base.encode64(salt)}$#{Base.encode64(stored)}:#{Base.encode64(server)}"
  end

  @doc false
  # the statements of a file: split at a `;` that ends a line and is not inside `$$`
  def statements(sql) do
    sql
    |> String.split("$$")
    |> Enum.with_index()
    |> Enum.flat_map(fn {part, i} ->
      if rem(i, 2) == 1,
        do: [{:in, "$$" <> part <> "$$"}],
        else: part |> String.split(~r/;[ \t]*(--[^\n]*)?(\n|$)/) |> Enum.map(&{:out, &1}) |> Enum.intersperse(:cut)
    end)
    |> Enum.chunk_by(&(&1 == :cut))
    |> Enum.map(fn chunk -> for({_, text} <- chunk, into: "", do: text) end)
    |> Enum.reject(&(&1 |> String.replace(~r/--[^\n]*/, "") |> String.trim() == ""))
  end
end

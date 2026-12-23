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

Postgrex.Types.define(Graphboard.DB.Types, [Graphboard.DB.UUID])

defmodule Graphboard.DB do
  @moduledoc """
  The one way to Postgres. `as/2` runs a function for a principal: in a transaction, as the role `graphboard_app`, with
  `graphboard.principal` set, so row security (`priv/sql/001_core.sql`) decides what it sees and may change. Nothing above
  this checks permissions a second time, and nothing above it can forget to.

  The login in `GRAPHBOARD_DATABASE_URL`, a superuser, is used only at the start: for the files of `priv/sql` that this database
  has not had, run in order, all in a transaction, and to give `graphboard_server` its password. All else is over that login, which by
  itself may do no more than `priv/sql/004_sign_in.sql` says.
  """
  use Supervisor
  require Logger

  @pool __MODULE__.Pool
  @login "graphboard_server"

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    conn = connection(opts[:url])
    # made from the superuser's, so that several servers agree on it and there is no other secret to keep
    password = :crypto.mac(:hmac, :sha256, conn[:password], @login) |> Base.encode16(case: :lower)
    migrate(conn, opts[:owner], opts[:key], password)
    conn = Keyword.merge(conn, username: @login, password: password)

    Supervisor.init(
      [
        {Postgrex, conn ++ [name: @pool, pool_size: 8, types: Graphboard.DB.Types]},
        %{
          id: :notify,
          start: {Postgrex.Notifications, :start_link, [conn ++ [name: Graphboard.DB.Notify, auto_reconnect: true]]}
        }
      ],
      strategy: :one_for_one
    )
  end

  @doc "Runs `fun` for principal `id`, all or nothing: `{:ok, result}` or `{:error, reason}`."
  def as(id, fun) when is_binary(id) do
    Postgrex.transaction(@pool, fn conn ->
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
    end)
  rescue
    e in Postgrex.Error -> {:error, reason(e)}
  end

  @doc "Rows as maps, inside `as/2`."
  def all(sql, params \\ []) do
    conn = Process.get(@pool) || raise "a query outside Graphboard.DB.as/2"
    rows(Postgrex.query!(conn, sql, params))
  end

  def one(sql, params \\ []), do: sql |> all(params) |> List.first()

  @doc "For this program itself, not for a principal, as `graphboard_server`: signing in, the change stream and pgGraph's index."
  def system(sql, params \\ []), do: @pool |> Postgrex.query!(sql, params) |> rows()

  defp rows(%{rows: nil}), do: []
  defp rows(%{columns: columns, rows: rows}), do: for(row <- rows, do: columns |> Enum.zip(row) |> Map.new())

  defp reason(%{postgres: %{code: :insufficient_privilege}}), do: :forbidden
  defp reason(%{postgres: %{message: message}}), do: message
  defp reason(e), do: Exception.message(e)

  defp connection(url) do
    uri = URI.parse(url)
    [user, password] = uri.userinfo |> String.split(":", parts: 2) |> Enum.map(&URI.decode/1)

    [
      hostname: uri.host,
      port: uri.port || 5432,
      username: user,
      password: password,
      database: String.trim_leading(uri.path, "/")
    ]
  end

  defp migrate(conn, owner, key, password) do
    {:ok, pid} = Postgrex.start_link((conn ++ [pool_size: 1, name: nil]) |> Keyword.delete(:name))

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

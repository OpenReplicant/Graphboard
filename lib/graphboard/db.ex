defmodule Graphboard.DB do
  @moduledoc """
  The one way to Postgres. `as/2` runs a function for a principal: in a transaction, as the role `graphboard_app`, with
  `graphboard.principal` set, so row security (`priv/sql/001_core.sql`) decides what it sees and may change. Nothing above
  this checks permissions a second time, and nothing above it can forget to.

  At the start the files of `priv/sql` that this database has not had are run, in order, each in a transaction.
  """
  use Supervisor
  require Logger

  @pool __MODULE__.Pool

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    conn = connection(opts[:url])
    migrate(conn, opts[:owner], opts[:key])

    Supervisor.init(
      [
        {Postgrex, conn ++ [name: @pool, pool_size: 8]},
        %{id: :notify, start: {Postgrex.Notifications, :start_link, [conn ++ [name: Graphboard.DB.Notify]]}}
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

  @doc "For this program itself, not for a principal: signing in and reading the change stream."
  def system(sql, params \\ []), do: @pool |> Postgrex.query!(sql, params) |> rows()

  defp rows(%{rows: nil}), do: []
  defp rows(%{columns: columns, rows: rows}), do: for(row <- rows, do: columns |> Enum.zip(row) |> Map.new(&value/1))

  # an id is 16 bytes in Postgres's own form; outside this module it is text
  defp value({name, <<_::128>> = id}),
    do: if(String.valid?(id) and String.printable?(id), do: {name, id}, else: {name, uuid(id)})

  defp value(pair), do: pair

  def uuid(<<a::binary-4, b::binary-2, c::binary-2, d::binary-2, e::binary-6>>),
    do: Enum.map_join([a, b, c, d, e], "-", &Base.encode16(&1, case: :lower))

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

  defp migrate(conn, owner, key) do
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

          if key do
            Postgrex.query!(
              c,
              "insert into graphboard.principal (name, admin, key_hash) values ($1, true, $2) on conflict (name) do update set admin = true, key_hash = excluded.key_hash",
              [owner, key]
            )
          end
        end,
        timeout: 60_000
      )

    GenServer.stop(pid)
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

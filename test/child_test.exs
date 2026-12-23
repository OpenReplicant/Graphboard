defmodule Graphboard.ChildTest do
  # not beside the others: it ends the connections they use
  use Graphboard.Case, async: false
  @moduletag :capture_log

  @moduledoc "Graphboard under a supervisor of another program."

  setup do
    url = System.fetch_env!("GRAPHBOARD_DATABASE_URL")
    super = url |> URI.parse() |> Map.fetch!(:userinfo) |> String.split(":") |> List.last()
    own = :crypto.mac(:hmac, :sha256, super, "graphboard_server") |> Base.encode16(case: :lower)
    # as short as `test`, the superuser's would be found in other words
    %{secrets: [url, ":#{super}@", own, System.fetch_env!("GRAPHBOARD_OWNER_KEY"), "planted-secret"]}
  end

  @doc false
  # every report there is, whole, as a log that keeps all of them would have it
  def log(%{} = event, %{config: to}),
    do: send(to, {:logged, inspect(event, limit: :infinity, printable_limit: :infinity)})

  defp logged(fun) do
    # what supervisors report too, which Elixir's Logger leaves out unless `handle_sasl_reports` is set
    %{filters: filters} = :logger.get_primary_config()
    :ok = :logger.set_primary_config(:filters, [])
    :ok = :logger.add_handler(__MODULE__, __MODULE__, %{level: :all, config: self()})
    fun.()
    Process.sleep(200)
    :logger.remove_handler(__MODULE__)
    :logger.set_primary_config(:filters, filters)
    drain([])
  end

  defp drain(all) do
    receive do
      {:logged, text} -> drain([text | all])
    after
      0 -> Enum.join(all, "\n")
    end
  end

  defp specs(pid) do
    for {id, child, type, _} <- Supervisor.which_children(pid), is_pid(child), reduce: [] do
      all ->
        spec =
          case id do
            # of a dynamic supervisor, such as that of the open pages, which gives no single one
            :undefined -> [inspect(:sys.get_state(pid), limit: :infinity)]
            id when is_atom(id) or is_tuple(id) -> [inspect(:supervisor.get_childspec(pid, id), limit: :infinity)]
            _ -> []
          end

        all ++ spec ++ if(type == :supervisor, do: specs(child), else: [])
    end
  end

  defp back(name, old) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old -> pid
      _ -> Process.sleep(20) && back(name, old)
    end
  end

  test "no secret is in a child specification, nor in a report of a crash or of a start that failed", %{
    secrets: secrets
  } do
    specs = specs(Process.whereis(Graphboard.Supervisor))
    assert length(specs) > 8

    text =
      logged(fn ->
        for name <- [Graphboard.DB.Pool, Graphboard.DB.Notify, Graphboard.DB] do
          old = Process.whereis(name)
          Process.exit(old, :kill)
          back(name, old)
        end

        back(Graphboard.Web.Endpoint, nil)
        Process.flag(:trap_exit, true)
        # there is one already
        assert {:error, _} =
                 Supervisor.start_link([{Graphboard, url: "planted-secret", key: "planted-secret"}],
                   strategy: :one_for_one
                 )
      end)

    # the reports are there, so what is not in them was left out
    assert text =~ "Graphboard.DB.Pool" and text =~ "start_error" and text =~ "child_terminated"
    for secret <- secrets, do: refute(Enum.join([text | specs]) =~ secret)
    # nor what an address that is none says of itself
    e = catch_error(DB.init(url: fn -> "postgres://planted-secret@h/d" end))
    refute Exception.message(e) =~ "planted-secret"
    # and it serves again
    assert %{"name" => _} = Access.me(Access.whose(System.fetch_env!("GRAPHBOARD_OWNER_KEY")))
  end

  test "its processes have names of its own, and it asks nothing of the host's configuration" do
    for {_, pid, _, _} <- Supervisor.which_children(Graphboard.Supervisor) do
      {:registered_name, name} = Process.info(pid, :registered_name)
      assert inspect(name) =~ ~r/^Graphboard\./
    end

    # what it needs is not taken from the program that Postgrex was compiled for
    assert {:ok, %{"a" => [%{"b" => 1.5}]}} =
             DB.as(Access.whose(System.fetch_env!("GRAPHBOARD_OWNER_KEY")), fn ->
               DB.one("select $1::jsonb as a", [[%{"b" => 1.5}]])
             end)
  end
end

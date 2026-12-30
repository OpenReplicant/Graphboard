defmodule Graphboard.Application do
  @moduledoc "Graphboard run alone, as `config/runtime.exs` sets it. In another program's release nothing starts here: see `Graphboard`."
  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    alone = Application.get_env(:graphboard, :alone)

    cond do
      alone == nil ->
        nothing()

      System.get_env("GRAPHBOARD_DATABASE_URL") == nil ->
        Logger.warning("GRAPHBOARD_DATABASE_URL is not set, so nothing is started")
        nothing()

      true ->
        {:ok, ip} = alone[:bind] |> to_charlist() |> :inet.parse_address()

        # read where they are used, so that no configuration or report holds them
        Graphboard.start_link(
          url: fn -> System.fetch_env!("GRAPHBOARD_DATABASE_URL") end,
          key: fn -> System.get_env("GRAPHBOARD_OWNER_KEY") end,
          owner: alone[:owner],
          port: alone[:port],
          bind: ip,
          embedder_url: alone[:embedder_url],
          embedder_model: alone[:embedder_model],
          embedder_wait: alone[:embedder_wait],
          grader_url: alone[:grader_url],
          grader_model: alone[:grader_model],
          grader_wait: alone[:grader_wait],
          extract: alone[:extract],
          wikipedia: alone[:wikipedia],
          passage_chars: alone[:passage_chars],
          time_zone: alone[:time_zone]
        )
    end
  end

  defp nothing, do: Supervisor.start_link([], strategy: :one_for_one)
end

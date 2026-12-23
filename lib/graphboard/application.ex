defmodule Graphboard.Application do
  @moduledoc false
  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    # the key is read here and handed on as a hash, so that no configuration or report holds it
    key = System.get_env("GRAPHBOARD_OWNER_KEY")

    children =
      case Application.get_env(:graphboard, :database) do
        nil ->
          Logger.warning("GRAPHBOARD_DATABASE_URL is not set, so nothing is started")
          []

        url ->
          [
            {Graphboard.DB,
             url: url, owner: Application.fetch_env!(:graphboard, :owner), key: key && Graphboard.Access.hash(key)},
            {Phoenix.PubSub, name: Graphboard.PubSub},
            Graphboard.SignIn,
            Graphboard.Changes,
            Graphboard.Index,
            Graphboard.Step.Runner.supervisor(),
            Graphboard.Web.Endpoint.child()
          ]
      end

    Supervisor.start_link(children, strategy: :rest_for_one, name: Graphboard.Supervisor)
  end
end

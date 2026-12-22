defmodule Graphboard.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # the key is read here and handed on as a hash, so that no configuration or report holds it
    key = System.get_env("GRAPHBOARD_OWNER_KEY")

    children =
      case Application.get_env(:graphboard, :database) do
        nil ->
          []

        url ->
          [
            {Graphboard.DB,
             url: url, owner: Application.fetch_env!(:graphboard, :owner), key: key && Graphboard.Access.hash(key)},
            {Phoenix.PubSub, name: Graphboard.PubSub},
            Graphboard.Changes,
            Graphboard.Index,
            Graphboard.Web.Endpoint.child()
          ]
      end

    Supervisor.start_link(children, strategy: :rest_for_one, name: Graphboard.Supervisor)
  end
end

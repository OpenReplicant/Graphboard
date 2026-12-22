defmodule Graphboard.Web.Endpoint do
  @moduledoc "The page and the API, on one port. Whoever calls gives a key: as a bearer token, or as the password of HTTP Basic, which a browser asks for."
  use Phoenix.Endpoint, otp_app: :graphboard

  @session [store: :cookie, key: "_graphboard", signing_salt: "session", same_site: "Strict"]

  @doc false
  def child do
    [port, bind] = for k <- [:port, :bind], do: Application.fetch_env!(:graphboard, k)
    {:ok, ip} = bind |> to_charlist() |> :inet.parse_address()

    {
      __MODULE__,
      # new at each start: a browser that was signed in signs in again by itself
      adapter: Bandit.PhoenixAdapter,
      pubsub_server: Graphboard.PubSub,
      render_errors: [formats: [html: Graphboard.Web.Error, json: Graphboard.Web.Error], layout: false],
      check_origin: :conn,
      server: true,
      http: [ip: ip, port: port],
      secret_key_base: Base.encode64(:crypto.strong_rand_bytes(48)),
      live_view: [signing_salt: Base.encode64(:crypto.strong_rand_bytes(12))]
    }
  end

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session]], longpoll: false

  plug Plug.Static, at: "/assets", from: :graphboard, only: ~w(app.js app.css force-graph.min.js)
  plug Plug.Static, at: "/assets/phoenix", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)
  plug Plug.Static, at: "/assets/live", from: {:phoenix_live_view, "priv/static"}, only: ~w(phoenix_live_view.min.js)
  plug Plug.Parsers, parsers: [:urlencoded, :json], json_decoder: JSON, length: 20_000_000
  plug Plug.Session, @session
  plug Graphboard.Web.Router
end

defmodule Graphboard.Web.Error do
  @moduledoc false
  def render(template, _), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule Graphboard.Web.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router
  import Plug.Conn
  import Graphboard.Web.SignIn, only: [own_writes: 2, by_key_or_session: 2, by_session: 2]
  alias Graphboard.Web.SignIn

  pipeline :site do
    plug :own_writes

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; form-action 'self'; frame-ancestors 'self' http://127.0.0.1:*"
    }
  end

  # what is sent is read when it is known who sends it; of whoever is still to sign in, a name and a password
  pipeline :api do
    plug :own_writes
    plug :by_key_or_session
    plug :put_secure_browser_headers, %{"cross-origin-resource-policy" => "same-origin"}
    plug Plug.Parsers, parsers: [:json], json_decoder: JSON, length: 20_000_000
  end

  pipeline :form do
    plug Plug.Parsers, parsers: [:urlencoded], length: 10_000
  end

  pipeline :page do
    plug :by_session
    plug :fetch_session
    # for the token that a live page connects with
    plug :protect_from_forgery
  end

  get "/health", Graphboard.Web.Health, []
  forward "/mcp", Graphboard.Web.MCP

  scope "/api" do
    pipe_through :api
    forward "/", Graphboard.Web.API
  end

  scope "/" do
    pipe_through [:site, :form]
    get "/sign-in", SignIn, :show
    post "/sign-in", SignIn, :sign_in
    post "/sign-out", SignIn, :sign_out
  end

  scope "/companion" do
    pipe_through :by_session
    forward "/", Graphboard.Web.Companion
  end

  scope "/" do
    pipe_through [:site, :page]

    live_session :page, root_layout: {Graphboard.Web.Page, :root}, session: {SignIn, :held, []}, on_mount: SignIn do
      live "/", Graphboard.Web.Page
      live "/people", Graphboard.Web.People
      live "/ontologies", Graphboard.Web.Ontologies
      live "/sources", Graphboard.Web.Sources
      live "/modules", Graphboard.Web.Modules
    end
  end
end

defmodule Graphboard.Web.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router
  import Plug.Conn

  pipeline :page do
    plug :fetch_session
    plug :sign_in
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'self' http://127.0.0.1:*"
    }
  end

  get "/health", Graphboard.Web.Health, []

  scope "/api" do
    pipe_through :sign_in
    forward "/", Graphboard.Web.API
  end

  scope "/" do
    pipe_through :page

    live_session :page, root_layout: {Graphboard.Web.Page, :root}, session: {__MODULE__, :who, []} do
      live "/", Graphboard.Web.Page
    end
  end

  @doc false
  def who(conn), do: %{"principal" => conn.assigns.principal}

  defp sign_in(conn, _) do
    key =
      case get_req_header(conn, "authorization") do
        ["Bearer " <> key] -> key
        ["Basic " <> _] -> with {_, key} <- Plug.BasicAuth.parse_basic_auth(conn), do: key
        _ -> nil
      end

    # a page of another site may not write here with a browser's saved password
    foreign? = conn.method != "GET" and get_req_header(conn, "sec-fetch-site") not in [[], ["same-origin"], ["none"]]
    id = is_binary(key) and not foreign? and Graphboard.Access.whose(key)

    if id,
      do: assign(conn, :principal, id),
      else:
        conn
        |> put_resp_header("www-authenticate", ~s(Basic realm="Graphboard"))
        |> send_resp(401, "a key is needed")
        |> halt()
  end
end

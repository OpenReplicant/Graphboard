defmodule Graphboard.Web.SignIn do
  @moduledoc """
  Who is asking, and the page where they sign in. A program gives its key as a bearer token, to `/api`. A browser has a cookie
  with the token of its session, which is in Postgres (`Graphboard.SignIn`), so it lasts over a restart of the server.

  A proxy that knows who is there may send that person's key with the request for a page: it opens a session as the form does, when
  the browser has none, so that somebody who has signed in to the proxy need not do it again.
  """
  use Phoenix.Component
  import Plug.Conn, except: [assign: 3]
  import Phoenix.Controller, only: [redirect: 2, html: 2, current_path: 1]
  alias Graphboard.{Access, SignIn}

  @cookie "graphboard"
  # only this site's own requests carry it; the desktop's frame is the same site, since a port does not count
  @cookie_options [http_only: true, same_site: "Strict", path: "/"]

  @doc "Nothing is changed for a page of another site, or of another port here, with what this browser holds."
  def own_writes(conn, _) do
    own? =
      conn.method in ["GET", "HEAD"] or
        case {get_req_header(conn, "sec-fetch-site"), get_req_header(conn, "origin")} do
          {[site], _} -> site in ["same-origin", "none"]
          # a browser says the first only over https or to this machine
          {[], [origin]} -> match?(%{host: h, port: p} when {h, p} == {conn.host, conn.port}, URI.parse(origin))
          {[], []} -> true
          _ -> false
        end

    if own?, do: conn, else: conn |> send_resp(403, "only from this site") |> halt()
  end

  @doc "For `/api`: by a key, or else by the browser's session."
  def by_key_or_session(conn, _) do
    id =
      case get_req_header(conn, "authorization") do
        ["Bearer " <> key] -> Access.whose(key)
        [] -> with %{"principal" => id} <- elem(session(conn), 1), do: id
        _ -> nil
      end

    if id,
      do: Plug.Conn.assign(conn, :principal, id),
      else: conn |> put_resp_header("www-authenticate", "Bearer") |> send_resp(401, "a key is needed") |> halt()
  end

  @doc "For the pages: by the browser's session, or a new one by the key that a proxy sent, or first to `/sign-in`."
  def by_session(conn, _) do
    case session(conn) do
      {hash, %{"principal" => principal, "id" => id}} ->
        Plug.Conn.assign(conn, :held, %{"principal" => principal, "session" => id, "hash" => hash})

      _ ->
        by_key(conn) || conn |> redirect(to: "/sign-in?" <> URI.encode_query(to: current_path(conn))) |> halt()
    end
  end

  # the page is asked for once more, now with the session
  defp by_key(%{method: "GET"} = conn) do
    with ["Bearer " <> key] <- get_req_header(conn, "authorization"),
         id when id != nil <- Access.whose(key),
         {:ok, token} <- SignIn.sign_in(Access.me(id)["name"], key, device(conn)) do
      conn |> keep(token) |> redirect(to: back(current_path(conn))) |> halt()
    else
      _ -> nil
    end
  end

  defp by_key(_), do: nil

  @doc "What a page that stays open knows of who has it. The hash is no use as a token."
  def held(conn), do: conn.assigns.held

  # A page that stays open ends with its session: at once when it is told, and else within a minute.
  def on_mount(:default, _params, %{"session" => id, "hash" => hash}, socket) do
    if Phoenix.LiveView.connected?(socket) do
      SignIn.subscribe(id)
      :timer.send_interval(60_000, {SignIn, :look})
    end

    if SignIn.signed_in(hash) do
      {:cont,
       Phoenix.LiveView.attach_hook(socket, :session, :handle_info, fn
         {SignIn, :ended}, s -> {:halt, out(s)}
         {SignIn, :look}, s -> {:halt, if(SignIn.signed_in(hash), do: s, else: out(s))}
         _, s -> {:cont, s}
       end)}
    else
      {:halt, out(socket)}
    end
  end

  defp out(socket), do: Phoenix.LiveView.redirect(socket, to: "/sign-in")

  @behaviour Plug
  @impl true
  def init(action), do: action

  @impl true
  def call(conn, :show) do
    to = back(fetch_query_params(conn).query_params["to"])
    if elem(session(conn), 1), do: redirect(conn, to: to), else: form(conn, 200, %{to: to, name: "", why: nil})
  end

  def call(conn, :sign_in) do
    %{"name" => name, "to" => to} = p = Map.merge(%{"name" => "", "to" => "/"}, conn.body_params)

    case SignIn.sign_in(name, p["password"], device(conn)) do
      {:ok, token} ->
        # whoever was signed in here before is so no longer
        if old = elem(session(conn), 0), do: SignIn.sign_out(old)

        conn |> keep(token) |> redirect(to: back(to))

      {:error, why} ->
        status = if why == :wait, do: 429, else: 401
        form(conn, status, %{to: back(to), name: if(is_binary(name), do: name, else: ""), why: why})
    end
  end

  def call(conn, :sign_out) do
    if hash = elem(session(conn), 0), do: SignIn.sign_out(hash)
    conn |> delete_resp_cookie(@cookie, @cookie_options) |> redirect(to: "/sign-in")
  end

  defp keep(conn, token),
    do: put_resp_cookie(conn, @cookie, token, [max_age: 30 * 86_400, secure: conn.scheme == :https] ++ @cookie_options)

  defp device(conn), do: conn |> get_req_header("user-agent") |> List.first("")

  defp session(conn) do
    case fetch_cookies(conn).cookies[@cookie] do
      nil -> {nil, nil}
      token -> SignIn.hash(token) |> then(&{&1, SignIn.signed_in(&1)})
    end
  end

  # only to a place on this site
  defp back("/sign-in" <> _), do: "/"

  defp back(to) when is_binary(to),
    do: if(Phoenix.URL.classify_local_path(to) == :ok and to =~ ~r/\A[!-~]+\z/, do: to, else: "/")

  defp back(_), do: "/"

  defp form(conn, status, assigns),
    do: conn |> put_status(status) |> html(assigns |> page() |> Phoenix.HTML.Safe.to_iodata())

  defp page(assigns) do
    ~H"""
    <!doctype html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Sign in · Graphboard</title>
        <link rel="icon" href="data:," />
        <link rel="stylesheet" href="/assets/app.css" />
      </head>
      <body>
        <main class="sign-in">
          <form method="post" action="/sign-in" class="card">
            <h1>Graphboard</h1>
            <p class="quiet">
              A graph that people and programs share. At the first start the name is <code>owner</code>; with Compose its key is shown by
              <code>docker compose exec graphboard cat /secrets/owner</code>.
            </p>
            <p :if={@why} class="wrong" role="alert">{said(@why)}</p>
            <label>Name <input name="name" value={@name} autocomplete="username" autocapitalize="none" required autofocus={@name == ""} /></label>
            <label>
              Password or key
              <input type="password" name="password" autocomplete="current-password" required autofocus={@name != ""} />
            </label>
            <input type="hidden" name="to" value={@to} />
            <button class="do">Sign in</button>
          </form>
        </main>
      </body>
    </html>
    """
  end

  @doc "Why somebody was not let in, in words."
  def said(:wrong), do: "That name and that password or key do not go together."

  def said(:wait),
    do: "Too many wrong tries in this name. Its password works again in at most fifteen minutes; its key still works."
end

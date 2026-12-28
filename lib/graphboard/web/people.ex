defmodule Graphboard.Web.People do
  @moduledoc """
  Your own password and sessions, who may see and change the boards you manage, and for an admin everybody there is. Everything is
  done as whoever signed in: what they may not do is not shown, and Postgres refuses it if it is asked for all the same.
  """
  use Phoenix.LiveView
  alias Graphboard.{Access, SignIn}

  @impl true
  def mount(_params, %{"principal" => id, "session" => session, "hash" => hash}, socket) do
    {:ok,
     socket
     |> assign(page_title: "People and access", me: Access.me(id), session: session, hash: hash)
     |> assign(note: nil, key: nil, asked: nil)
     # part of the ids of the forms: they are left alone while somebody fills them in, and are new and empty after something was done
     |> assign(forms: 0)
     |> load()}
  end

  defp load(s) do
    me = s.assigns.me["id"]
    people = Access.principals(me)

    assign(s,
      sessions: Access.sessions(me),
      boards: for(b <- Access.boards(me), b["manage"], do: b),
      grants: Access.grants(me),
      people: people,
      roles: for(%{"kind" => "role"} = r <- people, do: r)
    )
  end

  @impl true
  def handle_event("password", %{"password" => now, "new_password" => new}, s),
    do:
      {:noreply,
       done(s, SignIn.set_password(s.assigns.hash, now, new), "Your password is set. Your other sessions ended.")}

  def handle_event("end", %{"id" => id}, s),
    do: {:noreply, done(s, Access.end_session(me(s), id), "That session ended.")}

  def handle_event("grant", %{"board" => board, "name" => name} = p, s) do
    level = if p["level"] not in [nil, ""], do: p["level"]

    text =
      if level,
        do: "#{name} may now #{does(level)} #{board}.",
        else: "#{name} has no access of their own to #{board} now."

    {:noreply, done(s, Access.grant(me(s), board, name, level), text)}
  end

  def handle_event("visible", %{"board" => board, "visibility" => word}, s),
    do:
      {:noreply, done(s, Access.visible(me(s), board, word), "#{board} is #{String.downcase(String.trim(word))} now.")}

  def handle_event("add", %{"name" => name, "kind" => kind}, s) do
    name = String.trim(name)

    if name == "",
      do: {:noreply, done(s, {:error, "A name is needed."}, "")},
      else: {:noreply, keyed(s, Access.principal(me(s), name, kind))}
  end

  def handle_event("join", %{"who" => id, "role" => role}, s),
    do: {:noreply, done(s, Access.join(me(s), id, role), "#{name(s, id)} is in #{name(s, role)} now.")}

  def handle_event("leave", %{"id" => id, "role" => role}, s),
    do: {:noreply, done(s, Access.leave(me(s), id, role), "#{name(s, id)} is not in #{name(s, role)} any more.")}

  # asked here and not by the browser, which shows no question of a page in a frame
  def handle_event("ask", %{"what" => what, "id" => id}, s) when what in ["remove", "new_key"],
    do: {:noreply, assign(s, asked: {what, id})}

  def handle_event("ask", _, s), do: {:noreply, assign(s, asked: nil)}
  def handle_event("new_key", %{"id" => id}, s), do: {:noreply, keyed(s, Access.new_key(me(s), id))}

  def handle_event("remove", %{"id" => id}, s),
    do: {:noreply, done(s, Access.remove(me(s), id), "#{name(s, id)} is removed.")}

  def handle_event("seen", _, s), do: {:noreply, assign(s, key: nil)}

  defp keyed(s, {:ok, %{"key" => nil} = role}), do: done(s, :ok, "The role #{role["name"]} is there now.")
  defp keyed(s, {:ok, p}), do: s |> done(:ok, nil) |> assign(key: p)
  defp keyed(s, error), do: done(s, error, nil)

  defp done(s, ok, text) when ok in [:ok, {:ok, :ok}],
    do: s |> assign(note: text && {:ok, text}, asked: nil) |> update(:forms, &(&1 + 1)) |> load()

  defp done(s, {:error, why}, _), do: s |> assign(note: {:wrong, said(why)}, asked: nil) |> load()

  defp said(:forbidden), do: "You may not do that."
  defp said(:not_found), do: "That is not there any more."
  defp said(:length), do: "A password has at least 12 letters, and at most 72."
  defp said(:signed_out), do: "You are signed out."
  defp said(:wrong), do: "That is not your password or key now. Nothing was changed."
  defp said(:wait), do: Graphboard.Web.SignIn.said(:wait)
  defp said(why), do: if(why =~ "principal_name_key", do: "There is somebody of that name already.", else: why)

  defp me(s), do: s.assigns.me["id"]
  defp name(s, id), do: Enum.find_value(s.assigns.people, "Somebody", &(&1["id"] == id && &1["name"]))
  defp does("read"), do: "read"
  defp does("write"), do: "write to"
  defp does(_), do: "manage"

  @impl true
  def render(assigns) do
    ~H"""
    <main class="people">
      <header>
        <h1><.link navigate="/">Graphboard</.link></h1>
        <.link navigate="/ontologies" class="quiet">Ontologies</.link>
        <.link navigate="/sources" class="quiet">Sources</.link>
        <.link navigate="/modules" class="quiet">Modules</.link>
        <span class="quiet">{@me["name"]}</span>
        <form method="post" action="/sign-out"><button>Sign out</button></form>
      </header>

      <p :if={@note} class={["note", elem(@note, 0) == :wrong && "wrong"]} role="status">{elem(@note, 1)}</p>
      <section :if={@key} class="card key" role="status">
        <h2>The key of {@key["name"]}</h2>
        <p>It is shown this once. They sign in with their name and this key, and can then choose a password.</p>
        <input readonly value={@key["key"]} aria-label="The new key" />
        <button class="do" phx-click="seen">I have it</button>
      </section>

      <section class="card">
        <h2>Your password</h2>
        <form id={"password-#{@forms}"} phx-submit="password" phx-update="ignore" class="row">
          <input type="text" name="name" value={@me["name"]} autocomplete="username" hidden />
          <label>Password or key now <input type="password" name="password" autocomplete="current-password" required /></label>
          <label>New password <input type="password" name="new_password" autocomplete="new-password" minlength="12" maxlength="72" required /></label>
          <button class="do">Set it</button>
        </form>
        <p class="quiet">At least 12 letters. Your other sessions end, and your key goes on working.</p>
      </section>

      <section class="card">
        <h2>Where you are signed in</h2>
        <ul class="rows">
          <li :for={d <- @sessions}>
            <span class="who">{device(d["device"])}</span>
            <span class="quiet">since {day(d["created_at"])}, last seen {ago(d["seen_at"])}, until {day(d["ends_at"])}</span>
            <span :if={d["id"] == @session} class="act quiet">this one</span>
            <button :if={d["id"] != @session} class="act" phx-click="end" phx-value-id={d["id"]}>End it</button>
          </li>
        </ul>
      </section>

      <section :if={@boards != []} class="card">
        <h2>Boards you manage</h2>
        <section :for={b <- @boards} class="board">
          <h3>{b["name"]} <span class="quiet">owned by {b["owner"]}</span></h3>
          <form :if={@me["admin"] || b["owner"] == @me["name"]} id={"visible-#{b["id"]}-#{@forms}"} phx-submit="visible" class="row">
            <input type="hidden" name="board" value={b["name"]} />
            <label>Visibility <input name="visibility" value={b["visibility"]} list="visibilities" maxlength="40" autocomplete="off" required /></label>
            <button>Set it</button>
          </form>
          <ul class="rows">
            <li :for={g <- @grants[b["name"]] || []}>
              <span class="who">{g["name"]}</span>
              <form id={"level-#{b["id"]}-#{g["name"]}"} phx-change="grant" class="act">
                <input type="hidden" name="board" value={b["name"]} />
                <input type="hidden" name="name" value={g["name"]} />
                <select name="level" aria-label={"What #{g["name"]} may do with #{b["name"]}"}>
                  <option :for={l <- ~w(read write manage)} value={l} selected={l == g["level"]}>{l}</option>
                </select>
              </form>
              <button phx-click="grant" phx-value-board={b["name"]} phx-value-name={g["name"]}>Take away</button>
            </li>
          </ul>
        </section>
        <datalist id="visibilities"><option :for={v <- Enum.uniq(["private", "public" | Enum.map(@boards, & &1["visibility"])])} value={v} /></datalist>
        <p class="quiet">Visibility lets nobody in. It tells an assistant which boards it may pass on to a service outside: those that are public, or any other word it is set to.</p>
        <form id={"grant-#{@forms}"} phx-submit="grant" phx-update="ignore" class="row">
          <label>
            Let
            <select name="name" required>
              <option value=""></option>
              <option :for={p <- @people} value={p["name"]}>{p["name"]}</option>
            </select>
          </label>
          <label>
            do this
            <select name="level"><option :for={l <- ~w(read write manage)} value={l}>{l}</option></select>
          </label>
          <label>
            with
            <select name="board"><option :for={b <- @boards} value={b["name"]}>{b["name"]}</option></select>
          </label>
          <button class="do">Give access</button>
        </form>
      </section>

      <section :if={@me["admin"]} class="card">
        <h2>Everybody</h2>
        <ul class="rows">
          <li :for={p <- @people} id={"p-#{p["id"]}"}>
            <span class="who">{p["name"]}</span>
            <span class="quiet">{p["kind"]}{if p["admin"], do: ", admin"}</span>
            <button :for={r <- @roles} :if={r["id"] in p["roles"]} class="chip" phx-click="leave" phx-value-id={p["id"]} phx-value-role={r["id"]} aria-label={"Take #{p["name"]} out of #{r["name"]}"}>{r["name"]} ×</button>
            <span :if={p["id"] != @me["id"]} class="act">
              <button :if={p["kind"] != "role"} phx-click="ask" phx-value-what="new_key" phx-value-id={p["id"]}>New key</button>
              <button phx-click="ask" phx-value-what="remove" phx-value-id={p["id"]}>Remove</button>
            </span>
            <p :if={@asked && elem(@asked, 1) == p["id"]} class="asked" role="alert">
              {question(elem(@asked, 0), p["name"])}
              <button class="do" phx-click={elem(@asked, 0)} phx-value-id={p["id"]}>{if elem(@asked, 0) == "remove", do: "Remove", else: "Make a new key"}</button>
              <button phx-click="ask">Leave it</button>
            </p>
          </li>
        </ul>
        <form id={"add-#{@forms}"} phx-submit="add" phx-update="ignore" class="row">
          <label>Add <input name="name" autocomplete="off" required /></label>
          <label>
            as a
            <select name="kind"><option :for={k <- ~w(person agent role)} value={k}>{k}</option></select>
          </label>
          <button class="do">Add</button>
        </form>
        <form :if={@roles != []} id={"join-#{@forms}"} phx-submit="join" phx-update="ignore" class="row">
          <label>
            Put
            <select name="who" required>
              <option value=""></option>
              <option :for={p <- @people} :if={p["kind"] != "role"} value={p["id"]}>{p["name"]}</option>
            </select>
          </label>
          <label>
            in the role
            <select name="role"><option :for={r <- @roles} value={r["id"]}>{r["name"]}</option></select>
          </label>
          <button class="do">Put in</button>
        </form>
      </section>
    </main>
    """
  end

  defp question("remove", name), do: "Remove #{name}? Boards they own become yours. What they wrote stays."
  defp question(_, name), do: "The key, password and sessions that #{name} has now stop working."

  defp day(at), do: Calendar.strftime(at, "%-d %b %Y")

  defp ago(at) do
    case DateTime.diff(DateTime.utc_now(), at, :minute) do
      m when m < 2 -> "just now"
      m when m < 120 -> "#{m} minutes ago"
      m when m < 2880 -> "#{div(m, 60)} hours ago"
      m -> "#{div(m, 1440)} days ago"
    end
  end

  defp device(text) do
    first = fn names -> Enum.find_value(names, fn {sign, name} -> text =~ sign && name end) end
    program = first.([{"Firefox", "Firefox"}, {"Edg", "Edge"}, {"Chrome", "Chrome"}, {"Safari", "Safari"}])

    system =
      first.([
        {"Android", "Android"},
        {"iPhone", "iPhone"},
        {"Windows", "Windows"},
        {"Mac OS", "a Mac"},
        {"Linux", "Linux"}
      ])

    case {program, system} do
      {nil, _} -> "Another program"
      {program, nil} -> program
      {program, system} -> "#{program} on #{system}"
    end
  end
end

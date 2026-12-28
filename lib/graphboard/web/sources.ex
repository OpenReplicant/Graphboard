defmodule Graphboard.Web.Sources do
  @moduledoc """
  What fills the graph: of each board that the reader may read, who has written to it and from what; for an admin the steps, to turn
  on or off and to start again; and the sources there are to read from (`Graphboard.Load.sources/0`), each with its command.
  Everything is read as whoever signed in.
  """
  use Phoenix.LiveView
  alias Graphboard.{Access, Graph, Load, Step}

  # the page is read again this long after a change, and the steps also this often: a step that fails changes nothing
  @later 3_000
  @steps_every 10_000
  # the most writers, and the most origins, that are listed for one board
  @most 20

  @impl true
  def mount(_params, %{"principal" => id}, socket) do
    me = Access.me(id)

    if connected?(socket) do
      Phoenix.PubSub.subscribe(Graphboard.PubSub, "changed")
      if me["admin"], do: Process.send_after(self(), :steps, @steps_every)
    end

    {:ok,
     socket
     |> assign(page_title: "Sources", me: me, sources: Load.sources(), url: nil, asked: nil, note: nil, later?: false)
     |> load()
     |> steps()}
  end

  # the address the page was asked for at is the one a source is read to
  @impl true
  def handle_params(_, uri, s), do: {:noreply, assign(s, url: uri |> URI.parse() |> address())}

  defp address(uri), do: URI.to_string(%URI{scheme: uri.scheme, host: uri.host, port: uri.port})

  defp load(s) do
    me = s.assigns.me["id"]
    {:ok, writers} = Graph.writers(me)
    who = Enum.group_by(writers["principals"], & &1["board"])
    from = Enum.group_by(writers["origins"], & &1["board"])

    boards =
      for b <- Access.boards(me),
          do: Map.merge(b, %{"who" => Map.get(who, b["id"], []), "from" => Map.get(from, b["id"], [])})

    assign(s, boards: boards)
  end

  # for whoever is not an admin, Postgres gives none
  defp steps(s) do
    {:ok, steps} = Step.list(s.assigns.me["id"])
    assign(s, steps: steps)
  end

  @impl true
  def handle_info(:changed, %{assigns: %{later?: true}} = s), do: {:noreply, s}

  def handle_info(:changed, s) do
    Process.send_after(self(), :reload, @later)
    {:noreply, assign(s, later?: true)}
  end

  def handle_info(:reload, s), do: {:noreply, s |> assign(later?: false) |> load() |> steps()}

  def handle_info(:steps, s) do
    Process.send_after(self(), :steps, @steps_every)
    {:noreply, steps(s)}
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def handle_event("turn", %{"name" => name, "on" => on}, s) when on in ["true", "false"] do
    text = if on == "true", do: "#{name} is on.", else: "#{name} is off."
    {:noreply, done(s, Step.change(me(s), name, %{"active" => on == "true"}), text)}
  end

  def handle_event("ask", %{"name" => name}, s), do: {:noreply, assign(s, asked: name)}
  def handle_event("ask", _, s), do: {:noreply, assign(s, asked: nil)}

  def handle_event("again", %{"name" => name}, s),
    do: {:noreply, done(s, Step.again(me(s), name), "#{name} starts from the beginning.")}

  defp done(s, result, text) do
    note =
      case result do
        {:error, :not_found} -> {:wrong, "That is not there, or you may not change it."}
        {:error, why} -> {:wrong, if(is_binary(why), do: why, else: "That did not work.")}
        _ -> {:ok, text}
      end

    s |> assign(note: note, asked: nil) |> steps()
  end

  defp me(s), do: s.assigns.me["id"]

  @impl true
  def render(assigns) do
    assigns = assign(assigns, most: @most)

    ~H"""
    <main class="people sources">
      <header>
        <h1><.link navigate="/">Graphboard</.link></h1>
        <.link navigate="/ontologies" class="quiet">Ontologies</.link>
        <.link navigate="/people" class="quiet">People and access</.link>
        <.link navigate="/modules" class="quiet">Modules</.link>
        <span class="quiet">{@me["name"]}</span>
        <form method="post" action="/sign-out"><button>Sign out</button></form>
      </header>

      <p :if={@note} class={["note", elem(@note, 0) == :wrong && "wrong"]} role="status">{elem(@note, 1)}</p>

      <section class="card" aria-labelledby="written">
        <h2 id="written">What writes to your boards</h2>
        <p :if={@boards == []} class="quiet">There is no board that you may read yet.</p>
        <section :for={b <- @boards} id={"board-#{b["id"]}"} class="board">
          <h3>{b["name"]} <span class="quiet">{count(b["nodes"], "thing")}</span></h3>
          <p :if={b["who"] == [] and b["from"] == []} class="quiet">Nothing has been written here yet.</p>
          <div :if={b["who"] != [] or b["from"] != []} class="columns">
            <div>
              <h4>By whom</h4>
              <ul class="rows">
                <li :for={{w, i} <- Enum.with_index(Enum.take(b["who"], @most))}>
                  <span class="who">{w["name"] || "somebody who is gone"}</span>
                  <span class="quiet">{w["kind"]}</span>
                  <span class="amount quiet">{count(w["changes"], "change")}, last <.clock id={"who-#{b["id"]}-#{i}"} at={w["at"]} /></span>
                </li>
              </ul>
              <p :if={length(b["who"]) > @most} class="quiet">and {length(b["who"]) - @most} more</p>
            </div>
            <div>
              <h4>From what</h4>
              <ul class="rows">
                <li :for={{o, i} <- Enum.with_index(Enum.take(b["from"], @most))}>
                  <span class="who">{o["origin"]}</span>
                  <span class="amount quiet">{count(o["things"], "thing")}, {count(o["links"], "link")}, last <.clock id={"from-#{b["id"]}-#{i}"} at={o["at"]} /></span>
                </li>
              </ul>
              <p :if={length(b["from"]) > @most} class="quiet">and {length(b["from"]) - @most} more</p>
            </div>
          </div>
        </section>
      </section>

      <section :if={@me["admin"]} class="card" aria-labelledby="steps">
        <h2 id="steps">Steps</h2>
        <p :if={@steps == []} class="quiet">No step yet. A step is told what changed, and may add to the graph (docs/steps.md).</p>
        <ul class="rows">
          <li :for={t <- @steps} id={"step-#{t["name"]}"}>
            <span class="who">{t["name"]}</span>
            <span class={["state", state(t)]}>{state(t)}</span>
            <span class="quiet">{t["handled"]} handled, {t["added"]} added{if t["ran_at"], do: ", last"}<span :if={t["ran_at"]}> <.clock id={"ran-#{t["name"]}"} at={t["ran_at"]} /></span></span>
            <span class="act">
              <button phx-click="turn" phx-value-name={t["name"]} phx-value-on={to_string(!t["active"])} aria-label={"Turn #{t["name"]} #{if t["active"], do: "off", else: "on"}"}>{if t["active"], do: "Turn off", else: "Turn on"}</button>
              <button phx-click="ask" phx-value-name={t["name"]} aria-label={"Start #{t["name"]} again"}>Start again</button>
            </span>
            <p class="more quiet">
              <span :if={t["read"] == []}>It may read no board yet: give it <code>write</code> on one, under People and access.</span>
              <span :for={r <- t["read"]} class="reads">{r["board"]}: {r["unread"]} unread<span :if={r["failed"] > 0} class="wrong">, failed {times(r["failed"])}</span></span>
            </p>
            <p :if={t["error"]} class={["more", if(t["failed"] > 0, do: "wrong", else: "quiet")]}>
              Last error, <.clock id={"error-#{t["name"]}"} at={t["error_at"]} />: {t["error"]}
            </p>
            <p :if={@asked == t["name"]} class="asked" role="alert">
              Start {t["name"]} from the beginning? It is sent every change again.
              <button class="do" phx-click="again" phx-value-name={t["name"]}>Start again</button>
              <button phx-click="ask">Leave it</button>
            </p>
          </li>
        </ul>
      </section>

      <section class="card" aria-labelledby="kinds">
        <h2 id="kinds">Sources to read from</h2>
        <p class="quiet">
          Run the command where the files are, with Elixir and this repository, and the key of somebody who may write to the board in <code>GRAPHBOARD_KEY</code>.
          Read again as often as you like. <code>GRAPHBOARD_BOARD</code> names another board. With the image alone, see docs/run.md.
        </p>
        <ul class="rows">
          <li :for={k <- @sources} id={"source-#{k.name}"}>
            <span class="who"><b>{k.name}</b></span>
            <span class="quiet">to the board {k.board}</span>
            <p :if={k.about} class="more">{k.about}</p>
            <pre tabindex="0" aria-label={"The command for #{k.name}"}><code>bin/graphboard-load {@url} {k.name} {k.args || "..."}</code></pre>
            <p :if={k.watch} class="more quiet">With <code>watch</code> before <code>{k.name}</code> it goes on, and takes in what changes.</p>
          </li>
        </ul>
        <p class="quiet">Also: an agent writes over MCP, and a program with <code>POST /api/add</code>.</p>
      </section>
    </main>
    """
  end

  attr :id, :string, required: true
  attr :at, :any, required: true

  # the browser puts it in the time of its own place
  defp clock(assigns) do
    ~H|<time id={@id} phx-hook="Clock" datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%-d %b %H:%M")}</time>|
  end

  defp state(%{"active" => false}), do: "off"
  defp state(%{"failed" => n}) when n > 0, do: "failing"
  defp state(_), do: "on"

  defp times(1), do: "once"
  defp times(n), do: "#{n} times"

  defp count(1, what), do: "1 #{what}"
  defp count(n, what), do: "#{n} #{what}s"
end

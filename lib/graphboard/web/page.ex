defmodule Graphboard.Web.Page do
  @moduledoc """
  The graph on a page. The canvas is drawn by `priv/static/app.js`, which asks `GET /api/graph` once and is then told what changes; the
  panels around it are this LiveView's. Everything is read as whoever signed in.
  """
  use Phoenix.LiveView
  alias Graphboard.{Access, Changes, Graph}

  @impl true
  def mount(_params, %{"principal" => id}, socket) do
    boards = Access.boards(id)
    if connected?(socket), do: Enum.each(boards, &Changes.subscribe(&1["id"]))
    {:ok, terms} = Graph.terms(id)

    {:ok,
     assign(socket,
       page_title: "Graphboard",
       me: Access.me(id),
       boards: boards,
       hidden: [],
       kinds: for(%{"kind" => "thing"} = t <- terms, do: t["name"]),
       query: "",
       found: nil,
       open: nil,
       feed: []
     )}
  end

  @impl true
  def handle_event("ask", %{"query" => query}, s) do
    if String.trim(query) == "" do
      {:noreply, s |> assign(query: "", found: nil) |> push_event("light", %{ids: []})}
    else
      shown = for b <- s.assigns.boards, b["name"] not in s.assigns.hidden, do: b["name"]
      {:ok, found} = Graph.recall(s.assigns.me["id"], query, boards: shown, limit: 6)

      {:noreply,
       s |> assign(query: query, found: found) |> push_event("light", %{ids: Enum.map(found["named"], & &1["id"])})}
    end
  end

  def handle_event("open", %{"id" => id}, s), do: {:noreply, open(s, id)}
  def handle_event("close", _, s), do: {:noreply, s |> assign(open: nil) |> push_event("focus", %{id: nil})}

  def handle_event("board", %{"name" => name}, s) do
    hidden = if name in s.assigns.hidden, do: List.delete(s.assigns.hidden, name), else: [name | s.assigns.hidden]
    {:noreply, s |> assign(hidden: hidden) |> push_event("hide", %{boards: hidden})}
  end

  @impl true
  def handle_info({Changes, _board, changes}, s) do
    me = s.assigns.me["id"]

    ids = fn what, ops ->
      for(%{"what" => ^what, "op" => op, "id" => id} <- changes, op in ops, do: id) |> Enum.uniq()
    end

    gone = ids.("node", ["removed"]) ++ ids.("edge", ["removed"])
    {:ok, now} = Graph.things(me, ids.("node", ["added", "changed"]), ids.("edge", ["added", "changed"]))
    names = Map.new(now["nodes"], &{&1["id"], &1})

    news =
      for %{"what" => "node"} = c <- Enum.reverse(changes),
          n = names[c["id"]],
          uniq: true,
          do: %{id: n["id"], op: c["op"], name: n["name"], type: n["type"], at: c["at"]}

    s = s |> assign(feed: Enum.take(news ++ s.assigns.feed, 12)) |> push_event("changed", Map.put(now, "gone", gone))
    open = s.assigns.open
    {:noreply, if(open && Enum.any?(changes, &(&1["id"] == open.node["id"])), do: open(s, open.node["id"]), else: s)}
  end

  defp open(s, id) do
    me = s.assigns.me["id"]

    with {:ok, %{"nodes" => [%{"id" => id} = node | near], "edges" => edges}} <-
           Graph.neighbours(me, [id], hops: 1, limit: 300),
         {:ok, said} <- Graph.said(me, id) do
      by_id = Map.new(near, &{&1["id"], &1})

      links =
        edges
        |> Enum.filter(&(id in [&1["source"], &1["target"]] and &1["source"] != &1["target"]))
        |> Enum.group_by(&{&1["relation"], &1["source"] == id})
        |> Enum.map(fn {{relation, out?}, es} ->
          {relation, out?,
           for(e <- es, do: by_id[if(out?, do: e["target"], else: e["source"])]) |> Enum.reject(&is_nil/1)}
        end)
        |> Enum.sort_by(fn {_, _, ns} -> length(ns) end)

      s |> assign(open: %{node: node, links: links, said: said}) |> push_event("focus", %{id: id})
    else
      _ -> s
    end
  end

  def root(assigns) do
    ~H"""
    <!doctype html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <.live_title>{assigns[:page_title]}</.live_title>
        <link rel="icon" href="data:," />
        <link rel="stylesheet" href="/assets/app.css" />
        <script defer src="/assets/phoenix/phoenix.min.js">
        </script>
        <script defer src="/assets/live/phoenix_live_view.min.js">
        </script>
        <script defer src="/assets/force-graph.min.js">
        </script>
        <script defer src="/assets/app.js">
        </script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main id="top">
      <div id="graph" phx-hook="Graph" phx-update="ignore"></div>
      <section class="ask panel">
        <header>
          <h1>Graphboard</h1>
          <.link navigate="/people" title="Your password, people and access">{@me["name"]}</.link>
          <form method="post" action="/sign-out"><button>Sign out</button></form>
        </header>
        <form id="ask" phx-change="ask" phx-submit="ask">
          <input
            type="search"
            name="query"
            value={@query}
            placeholder="Ask, or name something"
            aria-label="Ask, or name something"
            phx-debounce="250"
            autocomplete="off"
            autofocus
          />
        </form>
        <div :if={@found} class="found">
          <p :if={@found["named"] != []} class="chips">
            <button :for={n <- Enum.take(@found["named"], 12)} class={"chip k-#{n["type"]}"} phx-click="open" phx-value-id={n["id"]}>{n["name"]}</button>
          </p>
          <p :if={@found["passages"] == [] and @found["named"] == []} class="quiet">Nothing on that yet.</p>
          <article :for={p <- @found["passages"]}>
            <h3>{p["title"]}</h3>
            <p>{short(p["text"], 260)}</p>
            <.from uri={p["uri"]} place={p["place"]} at={p["said_at"]} />
          </article>
        </div>
      </section>

      <aside :if={@open} class="thing panel" aria-label="The thing that is open">
        <button class="close" phx-click="close" aria-label="Close">×</button>
        <p class={"kind k-#{@open.node["type"]}"}>{words(@open.node["type"])}<span :if={@open.node["status"] == "provisional"}>, provisional</span></p>
        <h2>{@open.node["name"]}</h2>
        <p :if={@open.node["props"]["title"]} class="title">{@open.node["props"]["title"]}</p>
        <section :for={{relation, out?, near} <- @open.links}>
          <h3>{if out?, do: words(relation), else: "#{words(relation)} this"} <span class="count">{length(near)}</span></h3>
          <p class="chips">
            <button :for={n <- Enum.take(near, 24)} class={"chip k-#{n["type"]}"} phx-click="open" phx-value-id={n["id"]} title={n["props"]["title"]}>{n["name"]}</button>
            <span :if={length(near) > 24} class="quiet">and {length(near) - 24} more</span>
          </p>
        </section>
        <section :if={@open.said != []}>
          <h3>In words</h3>
          <article :for={p <- @open.said}>
            <p>{short(p["text"], 420)}</p>
            <.from uri={p["uri"]} place={p["place"]} at={p["said_at"]} />
          </article>
        </section>
      </aside>

      <footer>
        <div class="boards">
          <button :for={b <- @boards} phx-click="board" phx-value-name={b["name"]} aria-pressed={to_string(b["name"] not in @hidden)}>{b["name"]} <span class="count">{b["nodes"]}</span></button>
        </div>
        <ul class="legend">
          <li :for={k <- @kinds} class={"k-#{k}"}>{words(k)}</li>
        </ul>
        <ol class="feed" aria-live="polite" aria-label="What changed last">
          <li :for={c <- Enum.take(@feed, 4)} class={"k-#{c.type}"}><button phx-click="open" phx-value-id={c.id}>{c.name}</button> {if c.op == "added", do: "is new", else: "changed"}</li>
        </ol>
      </footer>
    </main>
    """
  end

  attr :uri, :string, required: true
  attr :place, :string, required: true
  attr :at, :any, required: true

  defp from(assigns) do
    ~H"""
    <p class="from">
      <a :if={String.starts_with?(@uri, "https://")} href={@uri} target="_blank" rel="noreferrer">{String.replace(@uri, ~r{^https://github.com/}, "")}</a>
      <span :if={not String.starts_with?(@uri, "https://")}>{@uri}</span>
      <span :if={@place != ""}>{@place}</span>
      <time :if={@at}>{Calendar.strftime(@at, "%-d %b %Y")}</time>
    </p>
    """
  end

  defp short(text, most), do: text |> String.replace(["**", "`"], "") |> cut(most)
  defp cut(text, most), do: if(String.length(text) > most, do: String.slice(text, 0, most) <> "…", else: text)

  defp words(name),
    do: name |> String.replace("_", " ") |> String.replace(~r/(?<=[a-z])(?=[A-Z])/, " ") |> String.downcase()
end

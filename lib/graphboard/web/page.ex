defmodule Graphboard.Web.Page do
  @moduledoc """
  The graph on a page, live. The canvas is drawn by `priv/static/graph.js`, which asks `GET /api/graph` once and is then told what
  changes, what is active (`Graphboard.Glow`) and what to show; the panels around it are this LiveView's. Beside it there may be a page of
  another program (`Graphboard.Web.Companion`). Everything is read as whoever signed in.
  """
  use Phoenix.LiveView
  alias Phoenix.LiveView.JS
  alias Graphboard.{Access, Action, Changes, Glow, Graph, News}
  alias Graphboard.Web.{Companion, Known, Laid}

  # the periods that "what changed" may be asked for, in minutes; 0 is from now on
  @periods [{0, "From now"}, {10, "10 min"}, {60, "Hour"}, {1440, "Day"}]
  @lines 60

  @impl true
  def mount(_params, %{"principal" => id}, socket) do
    boards = Access.boards(id)

    glow =
      if connected?(socket) do
        Enum.each(boards, &Changes.subscribe(&1["id"]))
        # something changed on any board: there may be one that was not there before
        Phoenix.PubSub.subscribe(Graphboard.PubSub, "changed")
        Action.subscribe()
        # after the first drawing, so that the graph does not wait for it
        send(self(), :companion)
        for {who, things} <- Glow.subscribe(id), do: send(self(), {Glow, who, things})
      end

    {:ok,
     socket
     |> assign(
       page_title: "Graph",
       me: Access.me(id),
       beside: Companion.beside(id),
       beside?: false,
       boards: boards,
       hidden: [],
       unlinked: [],
       query: "",
       found: nil,
       open: nil,
       laid: nil,
       news: [],
       fresh: [],
       unread: 0,
       changes?: false,
       period: nil,
       since: nil,
       glow: if(glow, do: %{}),
       periods: @periods,
       waiting: [],
       waiting?: false,
       wrong: nil
     )
     |> waiting()
     |> legend()}
  end

  @impl true
  def handle_event("ask", %{"query" => query}, s) do
    if String.trim(query) == "" do
      {:noreply, s |> assign(query: "", found: nil) |> push_event("asked", %{ids: nil})}
    else
      {:ok, found} = Graph.recall(s.assigns.me["id"], query, boards: shown(s), limit: 6)

      asked = %{ids: Enum.map(found["named"], & &1["id"]), texts: length(found["passages"])}
      {:noreply, s |> assign(query: query, found: found) |> push_event("asked", asked)}
    end
  end

  def handle_event("open", %{"id" => id}, s), do: {:noreply, s |> assign(wrong: nil, waiting?: false) |> open(id)}

  # what is proposed and waits for a yes or a no
  def handle_event("waiting", _, s),
    do:
      {:noreply,
       s
       |> assign(waiting?: not s.assigns.waiting?, wrong: nil, open: nil, changes?: false)
       |> push_event("focus", %{id: nil})}

  def handle_event("decide", %{"act" => id, "yes" => yes} = p, s) do
    act = Enum.find(s.assigns.waiting, &(&1["id"] == id))

    case act &&
           Action.decide(s.assigns.me["id"], id, yes == "true", %{
             "inputs" => act |> asked() |> typed(p["inputs"] || %{})
           }) do
      {:error, why} -> {:noreply, s |> assign(wrong: {id, why(why)}) |> waiting()}
      _ -> {:noreply, s |> assign(wrong: nil) |> waiting()}
    end
  end

  # somebody who may write says of a link that was learned that it is so, or of a link that it is not: as anybody adds a link
  def handle_event(answer, %{"link" => id}, %{assigns: %{open: %{node: node, known: known}}} = s)
      when answer in ["confirm", "retire"] do
    status = if answer == "confirm", do: "confirmed", else: "retired"

    with %{} = l <- known && Enum.find(known.learned["links"], &(&1["id"] == id and &1["write"])),
         edge = %{"source" => l["source"], "relation" => l["relation"], "target" => l["target"], "status" => status},
         {:ok, _} <- Graph.add(s.assigns.me["id"], l["board"], %{"edges" => [edge]}) do
      {:noreply, open(s, node["id"])}
    else
      _ -> {:noreply, s}
    end
  end

  def handle_event("act", %{"action" => name} = p, %{assigns: %{open: %{node: node} = open}} = s) do
    with %{} = action <- Enum.find(open.actions, &(&1["name"] == name and &1["thing"] == p["thing"])),
         what = %{"action" => name, "thing" => action["thing"], "inputs" => typed(action["inputs"], p["inputs"] || %{})},
         {:ok, act} <- Action.act(s.assigns.me["id"], node["board"], what) do
      {:noreply,
       assign(s,
         wrong: {{name, p["thing"]}, if(act["state"] == "done", do: "Done.", else: "Proposed: it waits for a yes.")}
       )}
    else
      {:error, why} -> {:noreply, assign(s, wrong: {{name, p["thing"]}, why(why)})}
      nil -> {:noreply, s}
    end
  end

  # how the thing that is open is shown: where it is in the graph, or laid out with what it is linked to
  def handle_event("laid", %{"as" => as}, s), do: {:noreply, assign(s, laid: if(as in Laid.layouts(), do: as))}

  def handle_event("close", _, s), do: {:noreply, s |> assign(open: nil) |> push_event("focus", %{id: nil})}

  def handle_event("board", %{"name" => name}, s) do
    hidden = if name in s.assigns.hidden, do: List.delete(s.assigns.hidden, name), else: [name | s.assigns.hidden]
    {:noreply, s |> assign(hidden: hidden) |> legend() |> push_event("hide", %{boards: hidden})}
  end

  # the links of one kind, out of the picture and back
  def handle_event("link_kind", %{"name" => name}, s) do
    unlinked =
      if name in s.assigns.unlinked, do: List.delete(s.assigns.unlinked, name), else: [name | s.assigns.unlinked]

    {:noreply, s |> assign(unlinked: unlinked) |> push_event("unlink", %{kinds: unlinked})}
  end

  # the list of what changed, over what is open
  def handle_event("changes", _, %{assigns: %{changes?: true, open: nil}} = s),
    do: {:noreply, s |> assign(changes?: false) |> only(nil)}

  def handle_event("changes", _, s) do
    s = s |> assign(changes?: true, unread: 0, fresh: [], open: nil) |> push_event("focus", %{id: nil})
    {:noreply, if(s.assigns.since, do: s, else: lines(s, last(s, nil, 300)))}
  end

  def handle_event("period", %{"of" => of}, s) do
    case Enum.find(@periods, fn {minutes, _} -> to_string(minutes) == of end) do
      {minutes, _} -> {:noreply, only(s, minutes)}
      nil -> {:noreply, only(s, nil)}
    end
  end

  # The whole of the change log that this person may see, in parts, for playing it: `[seconds, op, what, id, who]`. `who` counts in `people`.
  def handle_event("history", params, s) do
    me = s.assigns.me["id"]
    {:ok, %{"changes" => changes, "cursor" => cursor}} = Changes.since(me, params["after"], 5_000)
    people = News.people(me, changes)
    who = changes |> Enum.map(& &1["by"]) |> Enum.uniq()
    at = who |> Enum.with_index() |> Map.new()

    rows =
      for %{"what" => what} = c when what in ["node", "edge"] <- changes,
          do: [DateTime.to_unix(c["at"]), c["op"], what, c["id"], at[c["by"]]]

    {:reply, %{rows: rows, people: for(id <- who, do: News.whose(people, id)), cursor: cursor, more: changes != []}, s}
  end

  # what is expected, learned and disputed of the open thing comes after it, so that the thing does not wait
  @impl true
  def handle_async(:known, {:ok, {id, known}}, %{assigns: %{open: %{node: %{"id" => id}} = open}} = s),
    do: {:noreply, assign(s, open: %{open | known: known})}

  # of a thing that is no longer open, or that could not be read
  def handle_async(:known, _, s), do: {:noreply, s}

  @impl true
  def handle_info(:companion, s), do: {:noreply, assign(s, beside?: true)}

  def handle_info({Glow, who, things}, s) do
    glow = Map.put(s.assigns.glow, who, things)
    active = for {_, things} <- glow, {id, a} <- things, reduce: %{}, do: (m -> Map.update(m, id, a, &max(&1, a)))
    # only what this person may see is told to their page
    {:ok, %{"nodes" => nodes}} = Graph.things(s.assigns.me["id"], Map.keys(active), [])
    things = for n <- nodes, do: [n["id"], active[n["id"]]]
    {:noreply, s |> assign(glow: glow) |> push_event("glow", %{things: things, nodes: nodes})}
  end

  def handle_info({Changes, board, changes}, s) do
    # access may have been taken since the page began to listen
    if Enum.any?(Access.boards(s.assigns.me["id"]), &(&1["id"] == board)),
      do: changed(changes, s),
      else: {:noreply, s}
  end

  # whoever may see it is asked for again each time, so a board is not looked at here
  def handle_info({Action, _board}, s), do: {:noreply, waiting(s)}

  def handle_info(:changed, s) do
    boards = Access.boards(s.assigns.me["id"])
    new = Enum.map(boards, & &1["id"]) -- Enum.map(s.assigns.boards, & &1["id"])
    Enum.each(new, &Changes.subscribe/1)
    s = s |> assign(boards: boards) |> legend()
    {:noreply, if(new == [], do: s, else: push_event(s, "again", %{}))}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp waiting(s) do
    {:ok, acts} = Action.acts(s.assigns.me["id"], nil, "proposed")
    {:ok, actions} = Action.list(s.assigns.me["id"])
    of = Map.new(actions, &{&1["name"], &1["inputs"]})
    assign(s, waiting: for(a <- acts, do: Map.put(a, "asks", of[a["action"]] || [])))
  end

  defp asked(act), do: act["asks"]

  # a form gives text for everything
  defp typed(asks, given) do
    for %{"name" => name, "kind" => kind} <- asks, is_binary(given[name]), into: %{} do
      number = if kind == "number", do: Float.parse(String.trim(given[name]))
      {name, if(match?({_, ""}, number), do: whole(elem(number, 0)), else: given[name])}
    end
  end

  defp whole(n), do: if(n == trunc(n), do: trunc(n), else: n)

  defp why(:forbidden), do: "You may not do that on this board."
  defp why(why) when is_binary(why), do: why
  defp why(why), do: inspect(why)

  # the names of the boards that are not hidden
  defp shown(s), do: for(b <- s.assigns.boards, b["name"] not in s.assigns.hidden, do: b["name"])

  # the kinds that have a colour of their own (app.css); all others look the same
  @coloured ~w(Project Decision PullRequest File Component Turn)

  # the legend names only the kinds of the things that are in the picture; of many that look the same, only how many
  defp legend(s) do
    {:ok, kinds} = Graph.kinds(s.assigns.me["id"], shown(s))
    {own, alike} = Enum.split_with(kinds, &(&1 in @coloured))
    s = linked(s)
    if length(alike) > 5, do: assign(s, kinds: own, alike: alike), else: assign(s, kinds: kinds, alike: [])
  end

  defp linked(s) do
    {:ok, links} = Graph.link_kinds(s.assigns.me["id"], shown(s))
    assign(s, links: links)
  end

  defp changed(changes, s) do
    me = s.assigns.me["id"]

    ids = fn what, ops ->
      for(%{"what" => ^what, "op" => op, "id" => id} <- changes, op in ops, do: id) |> Enum.uniq()
    end

    edges = ids.("edge", ["added", "changed"])
    {:ok, now} = Graph.things(me, ids.("node", ["added", "changed"]), edges)
    # a link that was retired is not given, and goes from the picture as one that was removed
    gone = ids.("node", ["removed"]) ++ ids.("edge", ["removed"]) ++ (edges -- Enum.map(now["edges"], & &1["id"]))
    people = News.people(me, changes)

    by =
      for {id, theirs} <- Enum.group_by(changes, & &1["by"]),
          do: Map.put(News.whose(people, id), :ids, theirs |> Enum.map(& &1["id"]) |> Enum.uniq())

    # what was made before the time that is asked for may be told only now
    since = s.assigns.since
    kept = if since, do: Enum.filter(changes, &(DateTime.compare(&1["at"], since) != :lt)), else: changes

    s = if edges == [] and gone == [], do: s, else: linked(s)

    s =
      s
      |> lines(kept)
      |> assign(fresh: if(s.assigns.changes?, do: [], else: Enum.take(News.lines(me, changes) ++ s.assigns.fresh, 3)))
      |> update(:unread, &if(s.assigns.changes?, do: 0, else: &1 + length(changes)))
      |> push_event(
        "changed",
        Map.merge(now, %{"gone" => gone, "by" => by, "kept" => if(since, do: Enum.map(kept, & &1["id"]), else: [])})
      )

    open = s.assigns.open
    {:noreply, if(open && Enum.any?(changes, &(&1["id"] == open.node["id"])), do: open(s, open.node["id"]), else: s)}
  end

  defp last(s, from, most) do
    {:ok, changes} = Changes.last(s.assigns.me["id"], from, most)
    changes
  end

  defp lines(s, changes) do
    new = News.lines(s.assigns.me["id"], changes)

    assign(s,
      news: (new ++ s.assigns.news) |> Enum.uniq_by(& &1.id) |> Enum.sort_by(& &1.id, :desc) |> Enum.take(@lines)
    )
  end

  # the canvas and the list keep to what changed in the last `minutes`, or from now on; `nil` shows all again
  defp only(s, nil),
    do:
      s
      |> assign(period: nil, since: nil, news: [])
      |> then(&lines(&1, last(&1, nil, 300)))
      |> push_event("only", %{ids: nil})

  defp only(s, minutes) do
    from = DateTime.add(DateTime.utc_now(), -minutes, :minute)
    changes = last(s, from, 5_000)

    s
    |> assign(period: minutes, since: from, news: [])
    |> lines(changes)
    |> push_event("only", %{ids: changes |> Enum.map(& &1["id"]) |> Enum.uniq(), minutes: minutes})
  end

  defp open(s, id) do
    me = s.assigns.me["id"]

    with {:ok, %{"nodes" => [%{"id" => id} = node | near], "edges" => edges}} <-
           Graph.neighbours(me, [id], hops: 1, limit: 300),
         {:ok, said} <- Graph.said(me, id),
         {:ok, actions} <- Action.for_thing(me, id),
         {:ok, terms} <- Graph.terms(me) do
      by_id = Map.new(near, &{&1["id"], &1})

      links =
        edges
        |> Enum.filter(&(id in [&1["source"], &1["target"]] and &1["source"] != &1["target"]))
        |> Enum.group_by(&{&1["relation"], &1["source"] == id})
        |> Enum.map(fn {{relation, out?}, es} ->
          {relation, out?,
           for(e <- es, do: by_id[if(out?, do: e["target"], else: e["source"])])
           |> Enum.reject(&is_nil/1)
           |> Enum.uniq()}
        end)
        |> Enum.sort_by(fn {_, _, ns} -> length(ns) end)

      # until it is read anew, what was known of the same thing stays
      known = with %{node: %{"id" => ^id}, known: known} <- s.assigns.open, do: known, else: (_ -> nil)

      used = MapSet.new(edges, & &1["relation"])
      kinds = for t <- terms, t["name"] in used, into: %{}, do: {t["name"], t}

      s
      |> assign(
        open: %{node: node, links: links, edges: edges, kinds: kinds, said: said, actions: actions, known: known}
      )
      |> start_async(:known, fn -> {id, Known.read(me, node)} end)
      |> push_event("focus", %{id: id})
    else
      _ -> s
    end
  end

  def root(assigns) do
    # on every page of the site, since one goes to the other without loading again
    assigns = assign(assigns, :beside, Companion.beside(assigns.conn.assigns.held["principal"]))

    ~H"""
    <!doctype html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <.live_title suffix=" · Graphboard">{assigns[:page_title]}</.live_title>
        <link rel="icon" href="data:," />
        <link :if={@beside[:style]} rel="stylesheet" href={"/companion/" <> @beside.style} />
        <link rel="stylesheet" href="/assets/app.css" />
        <script defer src="/assets/phoenix/phoenix.min.js">
        </script>
        <script defer src="/assets/live/phoenix_live_view.min.js">
        </script>
        <script defer src="/assets/force-graph.min.js">
        </script>
        <script :if={@beside[:script]} defer src={"/companion/" <> @beside.script}>
        </script>
        <script defer src="/assets/graph.js">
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
    <main id="top" class={@beside && "two"}>
      <section :if={@beside} id="beside" aria-label={@beside.title}>
        <header>
          <h2>{@beside.title}</h2>
          <button data-dock="close" aria-label={"Close #{@beside.title}"} title="Close"><.icon name="left" /></button>
        </header>
        {if @beside?, do: live_render(@socket, @beside.view, id: "companion", session: @beside.session)}
      </section>
      <div
        :if={@beside}
        id="edge"
        phx-hook="Edge"
        phx-update="ignore"
        role="separator"
        aria-orientation="vertical"
        aria-label={"Width of #{@beside.title}"}
        tabindex="0"
      >
      </div>

      <div id="stage">
        <div id="graph" phx-hook="Graph" phx-update="ignore" data-agent={(@beside && @beside.title) || "The agent"}></div>

        <header class="bar">
          <button :if={@beside} data-dock="open" class="plain"><.icon name="right" />{@beside.title}</button>
          <h1>Graphboard</h1>
          <form id="ask" role="search" phx-change="ask" phx-submit="ask">
            <.icon name="search" />
            <input
              type="search"
              name="query"
              value={@query}
              placeholder="Ask or search"
              aria-label="Ask or search"
              phx-debounce="250"
              autocomplete="off"
              autofocus={!@beside}
            />
            <kbd aria-hidden="true">/</kbd>
          </form>
          <button phx-click="changes" aria-pressed={to_string(@changes? and !@open)} class="plain">
            Changes<span :if={@unread > 0} class="unread">{if @unread > 99, do: "99+", else: @unread}</span>
          </button>
          <button :if={@waiting != []} phx-click="waiting" aria-pressed={to_string(@waiting?)} class="plain">
            To decide<span class="unread">{length(@waiting)}</span>
          </button>
          <details id="me">
            <summary class="plain" title="Your password, people and access">{@me["name"]}</summary>
            <div class="panel">
              <.link navigate="/people">People and access</.link>
              <.link navigate="/ontologies">Ontologies</.link>
              <.link navigate="/sources">Sources</.link>
              <.link navigate="/modules">Modules</.link>
              <form method="post" action="/sign-out"><button>Sign out</button></form>
            </div>
          </details>
        </header>

        <section :if={@found} class="found panel" aria-label="What was found">
          <p :if={@found["named"] != []} class="chips">
            <.thing :for={n <- Enum.take(@found["named"], 12)} id={n["id"]} type={n["type"]} name={n["name"]} />
          </p>
          <p :if={@found["passages"] == [] and @found["named"] == []} class="quiet">Nothing on that yet.</p>
          <article :for={p <- @found["passages"]}>
            <h3>{p["title"]}</h3>
            <p>{short(p["text"], 260)}</p>
            <.from uri={p["uri"]} place={p["place"]} at={p["said_at"]} />
          </article>
        </section>

        <section :if={Enum.all?(@boards, &(&1["nodes"] == 0)) and !@found} class="fill panel" aria-label="How to begin">
          <p>Graphboard shows what people and agents know as things and the links between them. There is nothing here yet.</p>
          <p>
            Fill it from <.link navigate="/sources">Sources</.link>, or load
            <a href="https://github.com/OpenReplicant/Graphboard#start" target="_blank" rel="noreferrer">the sample</a>
            to look around.
          </p>
        </section>

        <Laid.map :if={@open && @laid} open={@open} as={@laid} unlinked={@unlinked} />

        <aside :if={@open} id="thing" class="side panel" aria-label="The thing that is open">
          <button class="close" phx-click="close" aria-label="Close"><.icon name="close" /></button>
          <p class={"kind k-#{@open.node["type"]}"}><a href={term(@open.node["type"])}>{words(@open.node["type"])}</a><span :if={@open.node["status"] == "provisional"}>, provisional</span></p>
          <h2>{@open.node["name"]}</h2>
          <p :if={title = Graph.title(@open.node)} class="title">{title}</p>
          <p :if={@open.links != []} class="choose" role="group" aria-label="How it is shown">
            <button :for={{as, name} <- [{nil, "Graph"}, {"lanes", "Lanes"}, {"web", "Web"}, {"rings", "Rings"}]} phx-click="laid" phx-value-as={as || "graph"} aria-pressed={to_string(@laid == as)}>{name}</button>
          </p>
          <section :if={@open.actions != []} id="actions">
            <h3>What may be done</h3>
            <details :for={a <- @open.actions} open={match?({_, _}, @wrong) and elem(@wrong, 0) == {a["name"], a["thing"]}}>
              <summary>{a["name"]}<span :if={a["called"]} class="quiet">: {a["called"]}</span></summary>
              <form phx-submit="act" data-action={a["name"]}>
                <p class="quiet">{a["about"]}</p>
                <input type="hidden" name="action" value={a["name"]} />
                <input type="hidden" name="thing" value={a["thing"]} />
                <.inputs asks={a["inputs"]} given={%{}} />
                <p :if={@wrong && elem(@wrong, 0) == {a["name"], a["thing"]}} role="status">{elem(@wrong, 1)}</p>
                <button class="do">{if a["waits"], do: "Propose", else: "Do it"}</button>
              </form>
            </details>
          </section>
          <Known.section :if={@open.known} known={@open.known} id={@open.node["id"]} />
          <section :for={{relation, out?, near} <- @open.links}>
            <h3><a href={term(relation)}>{words(relation)}</a>{if !out?, do: " this"} <span class="count">{length(near)}</span></h3>
            <p class="chips">
              <.thing :for={n <- Enum.take(near, 24)} id={n["id"]} type={n["type"]} name={n["name"]} title={Graph.title(n)} />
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

        <aside :if={@waiting? and !@open} id="waiting" class="side panel" aria-label="What waits for a yes or a no">
          <button class="close" phx-click="waiting" aria-label="Close"><.icon name="close" /></button>
          <h2>To decide</h2>
          <p :if={@waiting == []} class="quiet">Nothing waits.</p>
          <form :for={a <- @waiting} id={"act-#{a["id"]}"} phx-submit="decide">
            <h3>{a["action"]}</h3>
            <p><a href="#" phx-click="open" phx-value-id={a["thing"]}>{a["name"]}</a></p>
            <p class="quiet">{a["by"] || "somebody who is gone"} on {a["board"]}, <.clock id={"asked-#{a["id"]}"} at={a["at"]} /></p>
            <input type="hidden" name="act" value={a["id"]} />
            <.inputs asks={a["asks"]} given={a["inputs"]} />
            <p :if={@wrong && elem(@wrong, 0) == a["id"]} role="status">{elem(@wrong, 1)}</p>
            <p class="row">
              <button class="do" name="yes" value="true">Yes</button>
              <button name="yes" value="false" formnovalidate>No</button>
            </p>
          </form>
        </aside>

        <aside :if={@changes? and !@open} id="changes" class="side panel" aria-label="What changed">
          <button class="close" phx-click="changes" aria-label="Close"><.icon name="close" /></button>
          <h2>What changed</h2>
          <p class="choose" role="group" aria-label="Show only what changed">
            <button phx-click="period" phx-value-of="all" aria-pressed={to_string(@period == nil)}>All</button>
            <button :for={{m, name} <- @periods} phx-click="period" phx-value-of={m} aria-pressed={to_string(@period == m)}>{name}</button>
          </p>
          <p :if={@news == []} class="quiet">Nothing {if @since, do: "since", else: "yet"} <.clock :if={@since} id="since" at={@since} /></p>
          <ol class="news">
            <li :for={l <- @news} id={"line-#{l.id}"}><.line line={l} /><.clock id={"at-#{l.id}"} at={l.at} /></li>
          </ol>
        </aside>

        <ol :if={!@changes?} id="told" class="news" aria-live="polite" aria-label="What changed last">
          <li :for={l <- Enum.reverse(@fresh)} id={"told-#{l.id}"}><.line line={l} /></li>
        </ol>

        <div id="light" phx-update="ignore" aria-live="polite"></div>

        <footer class="bar">
          <div class="boards" role="group" aria-label="Boards">
            <button :for={b <- @boards} phx-click="board" phx-value-name={b["name"]} aria-pressed={to_string(b["name"] not in @hidden)}>{b["name"]} <span class="count">{b["nodes"]}</span></button>
          </div>
          <ul class="legend">
            <li :for={k <- @kinds} class={"k-#{k}"}><a href={term(k)}><.shape type={k} />{words(k)}</a></li>
            <li :if={@alike != []} class="k-Thing" title={Enum.map_join(@alike, ", ", &words/1)}><.shape type="Thing" />{length(@alike)} other kinds</li>
          </ul>
          <details :if={@links != []} id="links" phx-mounted={JS.ignore_attributes("open")}>
            <summary class="plain" title="Which kinds of links are shown">Links<span :if={@unlinked != []} class="unread">{length(@unlinked)} off</span></summary>
            <div class="panel" role="group" aria-label="Kinds of links">
              <button :for={k <- @links} phx-click="link_kind" phx-value-name={k} aria-pressed={to_string(k not in @unlinked)}>{words(k)}</button>
            </div>
          </details>
          <button data-time="open" class="plain"><.icon name="clock" />From the start</button>
        </footer>

        <div id="time" phx-update="ignore" hidden>
          <button data-time="play" aria-label="Play"></button>
          <time></time>
          <div class="track">
            <canvas aria-hidden="true"></canvas>
            <input type="range" min="0" max="0" value="0" aria-label="The board as it was" />
          </div>
          <button data-time="close" class="plain">Now</button>
        </div>
      </div>
    </main>
    """
  end

  attr :asks, :list, required: true
  attr :given, :map, required: true

  # what an action is given: with what was proposed in it, to be changed
  defp inputs(assigns) do
    ~H"""
    <label :for={i <- @asks}>
      {String.replace(i["name"], "_", " ")}<span :if={i["required"] == false} class="quiet"> if need be</span>
      <%= cond do %>
        <% i["kind"] == "choice" -> %>
          <select name={"inputs[#{i["name"]}]"} title={i["about"]} required={i["required"] != false}><option
              :if={@given[i["name"]] == nil or i["required"] == false}
              value=""
            ></option><option :for={c <- i["choices"]} selected={@given[i["name"]] == c}>{c}</option></select>
        <% i["kind"] == "text" -> %>
          <textarea name={"inputs[#{i["name"]}]"} rows="1" title={i["about"]} required={i["required"] != false}>{@given[i["name"]]}</textarea>
        <% true -> %>
          <input
            type={if i["kind"] == "day", do: "date", else: "text"}
            name={"inputs[#{i["name"]}]"}
            value={@given[i["name"]]}
            title={i["about"]}
            required={i["required"] != false}
          />
      <% end %>
    </label>
    """
  end

  attr :line, :map, required: true

  # who did what, in words; an agent has a sign of its own, so that it is not told by colour alone
  defp line(assigns) do
    ~H"""
    <p class={["by", @line.by.kind]}>
      <b>{if @line.by.me, do: "You", else: @line.by.name}</b>
      <%= for part <- @line.said do %>
        <%= case part do %>
          <% %{relation: r} -> %>
            <span class="quiet">({words(r)})</span>
          <% %{id: nil, name: name} -> %>
            <span>{name}</span>
          <% %{id: id, name: name} -> %>
            <a href="#" phx-click="open" phx-value-id={id}>{name}</a>
          <% text -> %>
            {text}
        <% end %>
      <% end %>
    </p>
    """
  end

  attr :id, :string, required: true
  attr :type, :string, required: true
  attr :name, :string, required: true
  attr :title, :string, default: nil

  defp thing(assigns) do
    ~H"""
    <button class={"chip k-#{@type}"} phx-click="open" phx-value-id={@id} title={@title}><.shape type={@type} />{@name}</button>
    """
  end

  # as graph.js draws them
  @shapes %{
    "Decision" => "M6 .5 11.5 6 6 11.5.5 6Z",
    "Component" => "M1.5 1.5h9v9h-9Z",
    "Turn" => "M6 1 11.5 10.5H.5Z",
    "File" => "M6 3.4a2.6 2.6 0 1 0 0 5.2 2.6 2.6 0 0 0 0-5.2Z",
    "PullRequest" => "M6 1a5 5 0 1 0 0 10A5 5 0 0 0 6 1Zm0 2.6a2.4 2.4 0 1 1 0 4.8 2.4 2.4 0 0 1 0-4.8Z"
  }
  attr :type, :string, required: true

  defp shape(assigns) do
    assigns = assign(assigns, :d, @shapes[assigns.type] || "M6 1a5 5 0 1 0 0 10A5 5 0 0 0 6 1Z")
    ~H|<svg class="shape" viewBox="0 0 12 12" aria-hidden="true"><path d={@d} /></svg>|
  end

  @icons %{
    "left" => "M10 3.5 5.5 8l4.5 4.5",
    "right" => "M6 3.5 10.5 8 6 12.5",
    "close" => "m4 4 8 8m0-8-8 8",
    "search" => "M7 2.5a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9Zm3.3 7.8 3.2 3.2",
    "clock" => "M8 2a6 6 0 1 0 0 12A6 6 0 0 0 8 2Zm0 2.8V8l2.2 1.6"
  }
  attr :name, :string, required: true

  defp icon(assigns) do
    assigns = assign(assigns, :d, @icons[assigns.name])
    ~H|<svg class="icon" viewBox="0 0 16 16" aria-hidden="true"><path d={@d} /></svg>|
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

  attr :id, :string, required: true
  attr :at, :any, required: true

  # the browser puts it in the time of its own place
  defp clock(assigns) do
    ~H"""
    <time id={@id} phx-hook="Clock" datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%-d %b %H:%M")}</time>
    """
  end

  # a kind's entry on the page of ontologies
  defp term(name),
    do: "/ontologies?" <> URI.encode_query(term: name) <> "#term-" <> URI.encode(name, &URI.char_unreserved?/1)

  defp short(text, most), do: text |> String.replace(["**", "`"], "") |> cut(most)
  defp cut(text, most), do: if(String.length(text) > most, do: String.slice(text, 0, most) <> "…", else: text)

  defp words(name),
    do: name |> String.replace("_", " ") |> String.replace(~r/(?<=[a-z])(?=[A-Z])/, " ") |> String.downcase()
end

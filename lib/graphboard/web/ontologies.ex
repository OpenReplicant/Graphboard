defmodule Graphboard.Web.Ontologies do
  @moduledoc """
  The ontologies (vocabularies) in use, which of them each board keeps to, and the catalog of published ontologies (`Graphboard.Ontology`), from
  which an admin takes what is wanted. Others may look. What is read from a file or a repository is shown as text, never as a link.
  """
  use Phoenix.LiveView
  alias Graphboard.{Access, Ontology, Vocabulary}
  alias Graphboard.Ontology.Export

  # the most terms of a preview that are shown at once
  @shown 200

  @impl true
  def mount(params, %{"principal" => id}, socket) do
    me = Access.me(id)

    socket =
      socket
      |> assign(page_title: "Ontologies", me: me, note: nil, words: "", topic: "", open: nil, asked: nil, at: nil)
      |> assign(preview: nil, onto: nil, reading: nil, found: nil, searched: nil, forms: 0)
      |> load()
      |> catalog()
      |> asked_for(params)

    socket =
      if me["admin"],
        do: allow_upload(socket, :file, accept: :any, max_file_size: 20_000_000),
        else: socket

    {:ok, socket}
  end

  defp me(s), do: s.assigns.me["id"]

  # a kind that another page leads to: the terms of its ontology are open at it
  defp asked_for(s, %{"term" => name}) do
    with {:ok, all} <- Graphboard.Graph.terms(me(s)),
         %{"vocabulary" => vocabulary} <- Enum.find(all, &(&1["name"] == name)),
         {:ok, terms} <- Ontology.terms(me(s), vocabulary) do
      assign(s, open: {vocabulary, terms}, at: name)
    else
      _ -> s
    end
  end

  defp asked_for(s, _), do: s

  defp load(s) do
    {:ok, vocabularies} = Vocabulary.list(me(s))

    boards =
      for b <- Access.boards(me(s)) do
        Map.put(b, "keeps", for(v <- vocabularies, b["name"] in v["boards"], do: v["name"]))
      end

    assign(s, vocabularies: vocabularies, boards: boards)
  end

  defp catalog(s), do: assign(s, catalog: Ontology.catalog(me(s), s.assigns.words, s.assigns.topic))

  @impl true
  def handle_event("search", %{"q" => q, "topic" => topic}, s),
    do: {:noreply, s |> assign(words: q, topic: topic) |> catalog()}

  def handle_event("repository", %{"repository" => repository, "q" => q}, s) do
    id = me(s)

    {:noreply,
     s
     |> assign(found: nil, searched: repository, note: nil, reading: "Asking the repository…")
     |> start_async(:search, fn -> Ontology.search(id, repository, q) end)}
  end

  def handle_event("open", %{"name" => name}, s) do
    open =
      with true <- !(s.assigns.open && elem(s.assigns.open, 0) == name),
           {:ok, terms} <- Ontology.terms(me(s), name),
           do: {name, terms},
           else: (_ -> nil)

    {:noreply, assign(s, open: open)}
  end

  def handle_event("keep", %{"board" => board} = p, s) do
    names = List.wrap(p["vocabularies"])

    text =
      if names == [],
        do: "#{board} may use every ontology now.",
        else: "#{board} keeps to #{Enum.join(names, ", ")} now, beside common and concepts."

    {:noreply, done(s, Vocabulary.keep(me(s), board, names), text)}
  end

  def handle_event("ask", %{"name" => name}, s), do: {:noreply, assign(s, asked: name)}
  def handle_event("ask", _, s), do: {:noreply, assign(s, asked: nil)}

  def handle_event("remove", %{"name" => name}, s),
    do: {:noreply, s |> assign(open: nil) |> done(Ontology.remove(me(s), name), "#{name} is taken out.")}

  def handle_event("catalog", %{"name" => name}, s), do: {:noreply, read(s, %{"name" => name})}

  # a newer version: by the catalog if it is of the catalog, else from where it was taken
  def handle_event("update", %{"name" => name}, s) do
    v = Enum.find(s.assigns.vocabularies, &(&1["name"] == name))
    entry = v && Enum.find(Ontology.catalog()["ontologies"], &(&1["namespace"] == v["iri"]))

    cond do
      entry -> {:noreply, read(s, %{"name" => entry["name"], "vocabulary" => name})}
      v && v["source"] -> {:noreply, read(s, %{"address" => v["source"], "vocabulary" => name})}
      true -> {:noreply, done(s, {:error, "It was taken from a file: give the newer file below."}, "")}
    end
  end

  def handle_event("result", %{"at" => at}, s) do
    case s.assigns.found && Enum.at(s.assigns.found, String.to_integer(at)) do
      %{"read" => given} -> {:noreply, read(s, given)}
      _ -> {:noreply, s}
    end
  end

  def handle_event("address", %{"address" => address, "vocabulary" => vocabulary}, s),
    do: {:noreply, read(s, given(%{"address" => String.trim(address)}, vocabulary))}

  def handle_event("chosen_file", _, s), do: {:noreply, s}

  def handle_event("file", %{"vocabulary" => vocabulary}, s) do
    case consume_uploaded_entries(s, :file, fn %{path: path}, _ -> {:ok, File.read!(path)} end) do
      [text] -> {:noreply, read(s, given(%{"file" => text}, vocabulary))}
      [] -> {:noreply, done(s, {:error, "Choose a file first."}, "")}
    end
  end

  def handle_event("filter", %{"filter" => filter}, s), do: {:noreply, update(s, :preview, &%{&1 | filter: filter})}

  def handle_event("toggle", %{"iri" => iri}, s) do
    {:noreply,
     update(s, :preview, fn p ->
       chosen = if iri in p.chosen, do: MapSet.delete(p.chosen, iri), else: MapSet.put(p.chosen, iri)
       %{p | chosen: chosen}
     end)}
  end

  def handle_event("choose_shown", _, s) do
    {:noreply,
     update(s, :preview, fn p ->
       %{p | chosen: Enum.reduce(shown(p), p.chosen, &MapSet.put(&2, &1["iri"]))}
     end)}
  end

  def handle_event("choose_none", _, s), do: {:noreply, update(s, :preview, &%{&1 | chosen: MapSet.new()})}

  def handle_event("names", %{"names" => names}, s),
    do: {:noreply, update(s, :preview, &%{&1 | names: Map.merge(&1.names, names)})}

  def handle_event("cancel", _, s), do: {:noreply, assign(s, preview: nil, onto: nil)}

  def handle_event("take", _, %{assigns: %{preview: p, onto: onto}} = s) when p != nil do
    # a name is passed on only where it is not the one that would be given anyway
    names =
      for t <- p.terms,
          name = String.trim(p.names[t["iri"]] || ""),
          name not in ["", t["name"]],
          into: %{},
          do: {t["iri"], name}

    case Ontology.take(me(s), onto, MapSet.to_list(p.chosen), names) do
      {:ok, taken} ->
        {:noreply, s |> assign(preview: nil, onto: nil, open: nil) |> done(:ok, told(taken))}

      error ->
        {:noreply, done(s, error, "")}
    end
  end

  def handle_event(_, _, s), do: {:noreply, s}

  defp given(map, vocabulary) do
    case String.trim(vocabulary || "") do
      "" -> map
      name -> Map.put(map, "vocabulary", name)
    end
  end

  # fetching and reading take a while: beside the page, which goes on
  defp read(s, given) do
    id = me(s)

    s
    |> assign(preview: nil, onto: nil, note: nil, reading: "Reading it…")
    |> cancel_async(:read)
    |> start_async(:read, fn ->
      with {:ok, onto} <- Ontology.read(id, given),
           {:ok, preview} <- Ontology.preview(id, onto),
           do: {:ok, onto, preview}
    end)
  end

  @impl true
  def handle_async(:read, {:ok, {:ok, onto, preview}}, s) do
    preview = %{
      title: preview["title"],
      iri: preview["iri"],
      version: preview["version"],
      licence: preview["licence"],
      address: preview["address"],
      vocabulary: preview["vocabulary"],
      triples: preview["triples"],
      left_out: preview["left_out"],
      differs: preview["differs"],
      terms: preview["terms"],
      filter: "",
      chosen: MapSet.new(),
      names: %{}
    }

    {:noreply, assign(s, reading: nil, onto: onto, preview: preview)}
  end

  def handle_async(:search, {:ok, {:ok, found}}, s), do: {:noreply, assign(s, reading: nil, found: found)}

  def handle_async(_, {:ok, error}, s), do: {:noreply, s |> assign(reading: nil) |> done(error, "")}
  def handle_async(_, {:exit, {:shutdown, :cancel}}, s), do: {:noreply, s}

  def handle_async(_, {:exit, _}, s),
    do: {:noreply, s |> assign(reading: nil) |> done({:error, "It could not be read."}, "")}

  defp done(s, ok, text) when ok in [:ok, {:ok, :ok}],
    do: s |> assign(note: {:ok, text}, asked: nil) |> update(:forms, &(&1 + 1)) |> load() |> catalog()

  defp done(s, {:error, why}, _), do: s |> assign(note: {:wrong, said(why)}, asked: nil) |> load()

  defp said(:forbidden), do: "You may not do that."
  defp said(:not_found), do: "That is not there any more."
  defp said(:busy), do: "Too much at once; try again."
  defp said(why), do: to_string(why)

  defp told(taken) do
    parts =
      [
        taken["added"] != [] && "#{length(taken["added"])} added",
        taken["updated"] != [] && "#{length(taken["updated"])} brought up to date",
        taken["used"] != [] &&
          "#{length(taken["used"])} are kinds that were there (#{list(Enum.map(taken["used"], & &1["name"]))})",
        taken["renamed"] != [] &&
          "named apart: #{list(Enum.map(taken["renamed"], &"#{&1["wanted"]} as #{&1["name"]}"))}"
      ]
      |> Enum.filter(& &1)

    "#{taken["vocabulary"]}: #{Enum.join(parts, "; ")}."
  end

  defp list(names) when length(names) > 8, do: Enum.join(Enum.take(names, 8), ", ") <> ", …"
  defp list(names), do: Enum.join(names, ", ")

  defp matching(p) do
    words = p.filter |> String.downcase() |> String.split()

    Enum.filter(p.terms, fn t ->
      text = String.downcase("#{t["name"]} #{t["label"]} #{t["about"]} #{t["kind"]}")
      Enum.all?(words, &String.contains?(text, &1))
    end)
  end

  defp shown(p), do: p |> matching() |> Enum.take(@shown)

  defp local(iri), do: iri |> String.split(["#", "/", ":"], trim: true) |> List.last()

  defp relation(%{"kind" => "thing", "parents" => []}), do: nil
  defp relation(%{"kind" => "thing", "parents" => parents}), do: "narrower than #{list(Enum.map(parents, &local/1))}"

  defp relation(%{"kind" => "link"} = t) do
    side = fn
      [] -> "anything"
      iris -> list(Enum.map(iris, &local/1))
    end

    "from #{side.(t["sources"])} to #{side.(t["targets"])}"
  end

  defp status(%{"status" => "taken"}), do: "taken before"
  defp status(%{"status" => "existing"} = t), do: "is the kind #{t["name"]} of #{t["of"]}"
  defp status(%{"status" => "clash"} = t), do: "#{t["wanted"]} is there already" <> also(t)
  defp status(%{"same_iri" => name}), do: "the kind #{name} has this IRI"
  defp status(_), do: nil

  defp also(%{"same_iri" => name}), do: "; the kind #{name} has this IRI"
  defp also(_), do: ""

  defp ends(ends), do: Enum.map_join(ends, ", ", fn [a, b] -> "#{a || "anything"} to #{b || "anything"}" end)

  defp path(kind, name), do: "/api/#{kind}/#{URI.encode(name, &URI.char_unreserved?/1)}/turtle"

  @impl true
  def render(assigns) do
    ~H"""
    <main class="people ontologies">
      <header>
        <h1><.link navigate="/">Graphboard</.link></h1>
        <.link navigate="/people" class="quiet">People and access</.link>
        <.link navigate="/sources" class="quiet">Sources</.link>
        <.link navigate="/modules" class="quiet">Modules</.link>
        <span class="quiet">{@me["name"]}</span>
        <form method="post" action="/sign-out"><button>Sign out</button></form>
      </header>

      <p :if={@note} class={["note", elem(@note, 0) == :wrong && "wrong"]} role="status">{elem(@note, 1)}</p>
      <p :if={@reading} class="note" role="status">{@reading}</p>

      <.preview :if={@preview} p={@preview} />

      <section class="card" id="in-use">
        <h2>Ontologies in use</h2>
        <ul class="rows">
          <li :for={v <- @vocabularies} id={"v-#{v["name"]}"}>
            <span class="who">{v["name"]}</span>
            <span class="quiet">
              {v["terms"]} {if v["terms"] == 1, do: "term", else: "terms"}<span :if={v["version"]}>, version {v["version"]}</span><span :if={v["builtin"]}>, came with Graphboard</span><span :if={v["boards"] != []}>; kept to by {list(v["boards"])}</span>
            </span>
            <span class="act">
              <button phx-click="open" phx-value-name={v["name"]} aria-expanded={to_string(!!(@open && elem(@open, 0) == v["name"]))}>Terms</button>
              <a href={path("vocabularies", v["name"])} download>Turtle</a>
              <button :if={@me["admin"] && v["taken_at"] && !v["builtin"]} phx-click="update" phx-value-name={v["name"]}>Newer version</button>
              <button :if={@me["admin"] && !v["builtin"]} phx-click="ask" phx-value-name={v["name"]}>Take out</button>
            </span>
            <p class="more quiet">{v["about"]}</p>
            <p :if={licence = Export.share_alike(v)} class="more quiet share-alike">
              Its Turtle carries descriptions under {String.slice(licence, 0, 200)}, a share-alike licence: pass them on under the same, and say
              where they are from.
            </p>
            <p :if={v["builtin"] && v["iri"]} class="more quiet">{v["iri"]}</p>
            <p :if={v["taken_at"] && !v["builtin"]} class="more quiet">
              {v["iri"]}<br />Licence: {String.slice(v["licence"] || "not stated", 0, 200)}. Taken {Calendar.strftime(v["taken_at"], "%-d %b %Y")}
              from {v["source"] || "a file"}.
            </p>
            <p :if={@asked == v["name"]} class="asked" role="alert">
              Take {v["name"]} and its kinds out? That is done only when nothing uses them.
              <button class="do" phx-click="remove" phx-value-name={v["name"]}>Take out</button>
              <button phx-click="ask">Leave it</button>
            </p>
            <table :if={@open && elem(@open, 0) == v["name"]} class="more terms">
              <tr><th>Term</th><th>Kind</th><th>Narrower than, or joins</th><th>Used</th></tr>
              <tr :for={t <- elem(@open, 1)} id={"term-#{t["name"]}"} class={t["name"] == @at && "at"}>
                <td>
                  <b>{t["name"]}</b>
                  <div :if={t["about"] not in [nil, ""]} class="quiet">{t["about"]}</div>
                  <div :if={t["iri"]} class="quiet">{if t["match"], do: "#{t["match"]}: "}{t["iri"]}</div>
                </td>
                <td>{t["kind"]}</td>
                <td>{if t["kind"] == "thing", do: t["parent"], else: ends(t["ends"])}</td>
                <td>{t["used"]}</td>
              </tr>
            </table>
          </li>
        </ul>
      </section>

      <section :if={@boards != []} class="card" id="boards">
        <h2>Boards</h2>
        <p class="quiet">A board keeps to what is ticked, beside common and concepts. With nothing ticked it may use all. What is on it already stays.</p>
        <section :for={b <- @boards} class="board">
          <h3>{b["name"]} <a class="quiet" href={path("boards", b["name"])} download>Turtle</a></h3>
          <p :if={!b["manage"]} class="quiet">{if b["keeps"] == [], do: "may use all", else: list(b["keeps"])}</p>
          <form :if={b["manage"]} id={"keep-#{b["id"]}-#{@forms}"} phx-submit="keep" class="ticks">
            <input type="hidden" name="board" value={b["name"]} />
            <label :for={v <- @vocabularies} :if={v["name"] not in ["common", "concepts"]}>
              <input type="checkbox" name="vocabularies[]" value={v["name"]} checked={v["name"] in b["keeps"]} /> {v["name"]}
            </label>
            <button>Set it</button>
          </form>
        </section>
      </section>

      <section class="card" id="catalog">
        <h2>Catalog</h2>
        <p class="quiet">Published ontologies, looked up at their sources on {@catalog["checked"]}.</p>
        <form id="search" class="row" phx-change="search" phx-submit="search">
          <label>Words <input type="search" name="q" value={@words} phx-debounce="200" autocomplete="off" /></label>
          <label>
            Topic
            <select name="topic">
              <option value="">any</option>
              <option :for={t <- @catalog["topics"]} selected={t == @topic}>{t}</option>
            </select>
          </label>
        </form>
        <ul class="rows">
          <li :for={e <- @catalog["ontologies"]} id={"c-#{e["name"]}"}>
            <span class="who">{e["title"]}</span>
            <span class="quiet">{e["topic"]}</span>
            <span class="act">
              <a href={e["home"]} target="_blank" rel="noreferrer">Home page</a>
              <button :if={@me["admin"]} phx-click="catalog" phx-value-name={e["name"]}>Preview</button>
            </span>
            <p class="more">{e["about"]}</p>
            <p class="more quiet">
              {e["publisher"]}, version {e["version"]}, {e["licence"]}<span :if={e["taken"]}>. In use as {e["taken"]}</span><span :if={e["newer"]}>: the catalog has a newer version</span>
            </p>
          </li>
        </ul>
        <p :if={@catalog["ontologies"] == [] and @catalog["repositories"] == []} class="quiet">Nothing in the catalog on that.</p>

        <h3 :if={@catalog["repositories"] != []}>Repositories</h3>
        <ul class="rows">
          <li :for={r <- @catalog["repositories"]} id={"r-#{r["name"]}"}>
            <span class="who">{r["title"]}</span>
            <span class="quiet">{r["topic"]}</span>
            <span class="act"><a href={r["home"]} target="_blank" rel="noreferrer">Home page</a></span>
            <p class="more">{r["about"]}</p>
            <p class="more quiet">{r["publisher"]}. {r["licence"]}</p>
            <form :if={@me["admin"] && r["search"]} class="more row" phx-submit="repository">
              <input type="hidden" name="repository" value={r["search"]} />
              <label>Search it <input type="search" name="q" autocomplete="off" required /></label>
              <button>Search</button>
            </form>
            <ul :if={@searched == r["search"] && @found} class="more rows">
              <li :if={@found == []} class="quiet">Nothing found.</li>
              <li :for={{f, at} <- Enum.with_index(@found)}>
                <span class="who">{f["title"]}</span>
                <span class="act"><button phx-click="result" phx-value-at={at}>Preview</button></span>
                <p class="more quiet">{f["about"]}<br />{f["iri"]} {f["licence"]}</p>
              </li>
            </ul>
          </li>
        </ul>
      </section>

      <section :if={@me["admin"]} class="card" id="own">
        <h2>Another ontology</h2>
        <form id={"address-#{@forms}"} class="row" phx-submit="address">
          <label>Address <input type="url" name="address" placeholder="https://" required /></label>
          <label>Name it <input name="vocabulary" maxlength="40" autocomplete="off" /></label>
          <button class="do">Preview</button>
        </form>
        <form id={"file-#{@forms}"} class="row" phx-submit="file" phx-change="chosen_file">
          <label>File, Turtle or RDF/XML <.live_file_input upload={@uploads.file} /></label>
          <label>Name it <input name="vocabulary" maxlength="40" autocomplete="off" /></label>
          <button class="do">Preview</button>
        </form>
        <p class="quiet">
          Turtle and RDF/XML, to 20 MB; JSON-LD is not read. Only https addresses of the public internet are fetched. Nothing that a file
          imports is fetched.
        </p>
      </section>
    </main>
    """
  end

  attr :p, :map, required: true

  defp preview(assigns) do
    assigns = assign(assigns, matching: length(matching(assigns.p)), shown: shown(assigns.p))

    ~H"""
    <section class="card" id="preview">
      <h2>{@p.title}</h2>
      <p class="quiet">
        {@p.iri}<br />Version {@p.version}. Licence: {String.slice(@p.licence, 0, 300)}<br />
        To be the ontology <b>{@p.vocabulary}</b>. {length(@p.terms)} terms in {@p.triples} triples; left out: {@p.left_out["value properties"]}
        properties whose values are texts or numbers, and {@p.left_out["other things declared"]} other things declared.
      </p>
      <div :if={@p.differs} class="differs">
        <p>Beside what was taken: {length(@p.differs["changed"])} changed, {length(@p.differs["gone"])} no longer in it, {@p.differs["new"]} not taken.</p>
        <ul class="rows">
          <li :for={c <- @p.differs["changed"]}><span class="who">{c["name"]}</span> <span class="quiet">{Enum.join(c["what"], ", ")}</span></li>
          <li :for={g <- @p.differs["gone"]}><span class="who">{g}</span> <span class="quiet">no longer in the file; it stays</span></li>
        </ul>
        <p class="quiet">Taking brings what was taken up to date, with or without more terms.</p>
      </div>

      <form id="filter" class="row" phx-change="filter" phx-submit="filter">
        <label>Find a term <input type="search" name="filter" value={@p.filter} phx-debounce="200" autocomplete="off" /></label>
        <button type="button" phx-click="choose_shown">Choose those shown</button>
        <button type="button" phx-click="choose_none">Choose none</button>
      </form>
      <p class="quiet">
        {MapSet.size(@p.chosen)} chosen. {length(@shown)} of {@matching} shown. The wider kinds a term needs come with it, and for a link
        the kinds it joins.
      </p>
      <form id="terms" phx-change="names" phx-submit="take">
        <ul class="rows">
          <li :for={t <- @shown}>
            <label class="who">
              <input type="checkbox" checked={t["iri"] in @p.chosen or t["status"] == "taken"} disabled={t["status"] == "taken"} phx-click="toggle" phx-value-iri={t["iri"]} />
              {t["name"]}
            </label>
            <span class="quiet">{t["kind"]}<span :if={relation(t)}>, {relation(t)}</span></span>
            <span :if={status(t)} class={["act", "status", t["status"]]}>{status(t)}</span>
            <p :if={t["status"] in ["clash", "existing"] or t["same_iri"]} class="more">
              <label>
                Name here
                <input name={"names[#{t["iri"]}]"} value={@p.names[t["iri"]] || t["name"]} maxlength="60" autocomplete="off" phx-debounce="300" />
              </label>
            </p>
            <p :if={t["about"] != ""} class="more quiet">{cut(t["about"], 240)}</p>
          </li>
        </ul>
        <p class="row">
          <button class="do">Take</button>
          <button type="button" phx-click="cancel">Leave it</button>
        </p>
      </form>
    </section>
    """
  end

  # to a length, at the end of a word, and with a sign that there is more
  defp cut(text, most) do
    if String.length(text) <= most,
      do: text,
      else: (text |> String.slice(0, most) |> String.replace(~r/\s+\S*\z/u, "")) <> "…"
  end
end

defmodule Graphboard.Step.Wikipedia.Article do
  @moduledoc """
  Finds the article about a subject and reads what a graph can use of it. Only the subject is sent out. What is meant by it, when somebody said so, stays here, where it chooses between the
  articles that there are.

  `find/3` asks for the page of that name, which may lead on to another (a redirect, also to a section of one), for the pages that it may refer to, and for what a search
  finds. `read/2` takes the article's text, and from Wikidata what it is linked to. MediaWiki's Action API, one request after another, as
  [its etiquette](https://www.mediawiki.org/wiki/API:Etiquette) asks.
  """
  alias Graphboard.{Embedder, HTTP}

  @agent "Graphboard/#{Mix.Project.config()[:version]} (https://github.com/OpenReplicant/Graphboard)"
  @timeout 20_000
  # how many requests may go out without a pause, after a quiet time
  @at_once 20

  # how a candidate is chosen, set by trial (docs/spec.md): what its name counts for, each word that it shares with what is meant, the same without an embedder, and how
  # far ahead it has to be to be sure
  @named 0.05
  @shared 0.02
  @shared_alone 0.06
  @ahead 0.05
  # how much of an article's beginning is read to tell close ones apart
  @beginning 800
  # of the pages that a name may refer to, 50 at a time
  @lists 4

  # what is written last, when there is room: how it came about says less of what it is
  @later ~w(history origins origin etymology background development name terminology)
  @never ~w(references notes citations sources bibliography gallery footnotes) ++
           ["see also", "external links", "further reading", "notes and references", "works cited"]

  # Wikidata's links, and what they are here; `:back` is the other way round
  @links %{
    "P279" => {"broader", :on, nil},
    "P31" => {"is_a", :on, nil},
    "P361" => {"part_of", :on, nil},
    "P527" => {"part_of", :back, "part"},
    "P186" => {"part_of", :back, "substance"},
    "P737" => {"related", :on, "influenced by"}
  }
  @most_links 20

  @doc """
  The article about `subject`; `meant` is what is meant by it, in some words, or `nil`. `{:ok, found}` has its `:title`, its `:item` (Wikidata's number), its `:section` when it is only a part of an
  article that speaks of the subject, how `:sure` it is that this is meant, and `:others`, the titles that could be meant too. `{:none, titles}`: none, or it cannot be said which of these.
  """
  def find(subject, meant, settings) do
    with {:ok, page, section} <- named(subject, settings),
         {:ok, listed} <- listed(subject, page, settings),
         {:ok, found} <- if(page == nil or meant, do: search(subject, settings), else: {:ok, []}) do
      # the page of that name first
      page = if page && not list?(page), do: Map.put(page, :named, true)
      all = ([page | listed ++ found] -- [nil]) |> Enum.reject(&list?/1) |> Enum.uniq_by(& &1.title)

      with {:ok, chosen} <- choose(subject, meant, page, all, settings) do
        case chosen do
          {nil, _, could_be} ->
            {:none, could_be}

          {one, sure, others} ->
            {:ok, %{title: one.title, item: one.item, section: one[:named] && section, sure: sure, others: others}}
        end
      end
    end
  end

  @doc "The article that Wikidata's `item` has in this language, as `find/3` gives it."
  def of_item(item, settings) do
    site = settings.language <> "wiki"

    with {:ok, answer} <- wikidata(settings, action: "wbgetentities", ids: item, props: "sitelinks", sitefilter: site) do
      case answer["entities"][item]["sitelinks"][site]["title"] do
        nil -> {:none, []}
        title -> {:ok, %{title: title, item: item, section: nil, sure: 0.9, others: []}}
      end
    end
  end

  # what the page of that name is, and the section that it leads to
  defp named(subject, settings) do
    with {:ok, answer} <- pages(settings, titles: subject, redirects: 1) do
      section =
        with [%{"tofragment" => to} | _] <- answer["query"]["redirects"],
             do: String.replace(to, "_", " "),
             else: (_ -> nil)

      {:ok, answer |> candidates() |> List.first(), section}
    end
  end

  # the pages that this name may refer to
  defp listed(subject, page, settings) do
    title = if page && page.list, do: page.title, else: "#{subject} (disambiguation)"
    more(title, %{}, @lists, [], settings)
  end

  defp more(_, _, 0, had, _), do: {:ok, had}

  defp more(title, next, left, had, settings) do
    asked = [generator: "links", titles: title, gplnamespace: 0, gpllimit: 50, redirects: 1] ++ Map.to_list(next)

    with {:ok, answer} <- pages(settings, asked) do
      had = had ++ candidates(answer)
      next = for {"gpl" <> _ = k, v} <- answer["continue"] || %{}, into: %{}, do: {k, v}
      if next == %{}, do: {:ok, had}, else: more(title, next, left - 1, had, settings)
    end
  end

  # what a search finds has to say the name, in its title or at its beginning: there is always something that is a little like it
  defp search(subject, settings) do
    asked = [
      generator: "search",
      gsrsearch: subject,
      gsrlimit: 10,
      exintro: 1,
      explaintext: 1,
      exlimit: "max",
      redirects: 1
    ]

    with {:ok, answer} <- pages(settings, asked, "|extracts") do
      saying =
        for p <- answer["query"]["pages"] || [],
            plain("#{p["title"]} #{p["extract"]}") =~ plain(subject),
            do: p["title"]

      {:ok, answer |> candidates() |> Enum.filter(&(&1.title in saying))}
    end
  end

  defp candidates(answer) do
    for p <- Enum.sort_by(answer["query"]["pages"] || [], &(&1["index"] || 0)),
        p["missing"] != true,
        p["invalid"] != true do
      props = p["pageprops"] || %{}

      %{
        title: p["title"],
        item: props["wikibase_item"],
        about: p["description"] || "",
        list: is_map_key(props, "disambiguation")
      }
    end
  end

  defp list?(page), do: page.list or page.title =~ ~r/^(List of|Index of|Outline of) /

  # nothing said of what is meant: what bears the name, when there is such a thing
  defp choose(subject, nil, page, all, _) do
    others = for c <- all, c != page, called?(c, subject), do: c.title
    {:ok, {page, if(others == [], do: 0.9, else: 0.5), Enum.take(others, 8)}}
  end

  # What is said in a line about each decides when one is well ahead. Of those that are close, what their articles begin with is read as well; when that does not tell them apart either,
  # none is taken.
  defp choose(subject, meant, _, all, settings) do
    case ahead(subject, meant, all, & &1.about) do
      [] ->
        {:ok, {nil, 0, all |> Enum.filter(&called?(&1, subject)) |> Enum.map(& &1.title) |> Enum.take(8)}}

      [one] ->
        {:ok, {one, 0.9, []}}

      close ->
        close = Enum.take(close, 9)

        with {:ok, begin} <- beginnings(close, settings) do
          case ahead(subject, meant, close, &(begin[&1.title] || &1.about)) do
            [one] -> {:ok, {one, 0.7, for(c <- close, c != one, do: c.title)}}
            _ -> {:ok, {nil, 0, Enum.map(close, & &1.title)}}
          end
        end
    end
  end

  # those that are not far behind the first, by how alike what is said of them is to what is meant; none when nothing speaks for any
  defp ahead(_, _, [], _), do: []

  defp ahead(subject, meant, pages, about) do
    texts = Enum.map(pages, &"#{&1.title}: #{about.(&1)}")
    task = "Given a word and what is meant by it, find the article about that"
    alike = Embedder.alike(task, "#{subject}: #{meant}", texts)
    shared = if alike, do: @shared, else: @shared_alone
    said = words(meant)

    ranked =
      [pages, texts, alike || List.duplicate(0, length(pages))]
      |> Enum.zip_with(fn [page, text, near] ->
        name = if page[:named] || starts?(page, subject), do: @named, else: 0
        {page, near + name + shared * min(3, MapSet.size(MapSet.intersection(said, words(text))))}
      end)
      |> Enum.sort_by(&(-elem(&1, 1)))

    [{_, most} | _] = ranked
    if most <= 0, do: [], else: for({page, s} <- ranked, most - s < @ahead, do: page)
  end

  defp beginnings(pages, settings) do
    titles = Enum.map_join(pages, "|", & &1.title)

    with {:ok, answer} <- api(settings, titles: titles, prop: "extracts", exintro: 1, explaintext: 1, exlimit: "max") do
      {:ok,
       for(
         %{"extract" => text, "title" => title} <- answer["query"]["pages"],
         into: %{},
         do: {title, String.slice(text, 0, @beginning)}
       )}
    end
  end

  # `Riddim (genre)` is called riddim
  defp called?(page, subject), do: page.title |> String.replace(~r/ \(.*\)$/, "") |> plain() == plain(subject)
  # and `House music` begins with it
  defp starts?(page, subject),
    do: called?(page, subject) or String.starts_with?(plain(page.title), plain(subject) <> " ")

  defp plain(text), do: text |> String.downcase() |> String.replace("-", "")

  @common MapSet.new(~w(the and that with for from when which are was what who has have its into this))
  defp words(text),
    do:
      ~r/\p{L}{3,}/u
      |> Regex.scan(String.downcase(text))
      |> List.flatten()
      |> MapSet.new()
      |> MapSet.difference(@common)

  ## What it says

  @doc """
  Reads the article that was found: its `:url`, the address of just this version (`:version`), when it was written (`:at`), its first sentence (`:first`), its `:text` up to `settings.chars`, with headings; and from
  Wikidata the names it has (`:called`), what it is linked to (`:links`), and the addresses of `:pictures` and `:sounds`.
  """
  def read(found, settings) do
    asked = [
      titles: found.title,
      prop: "extracts|revisions",
      explaintext: 1,
      exsectionformat: "wiki",
      rvprop: "ids|timestamp",
      redirects: 1
    ]

    with {:ok, answer} <- api(settings, asked) do
      case answer["query"]["pages"] do
        [%{"extract" => text, "revisions" => [%{"revid" => id, "timestamp" => at} | _], "title" => title}]
        when text != "" ->
          url =
            "#{settings.wikipedia}/wiki/#{title |> String.replace(" ", "_") |> URI.encode(&(URI.char_unreserved?(&1) or &1 in ~c"(),:/"))}"

          with {:ok, more} <- known(found, settings) do
            {:ok,
             Map.merge(more, %{
               title: title,
               url: url <> if(found.section, do: "#" <> String.replace(found.section, " ", "_"), else: ""),
               version: "#{settings.wikipedia}/w/index.php?oldid=#{id}",
               at: at,
               first: first(text),
               text: text(text, found.section, settings.chars)
             })}
          end

        _ ->
          {:none, []}
      end
    end
  end

  # a sentence ends after two small letters or a bracket: not after `c.`, `St.` or `J. S.`
  defp first(text) do
    text
    |> String.split("\n", trim: true)
    |> List.first("")
    |> String.split(~r/(?<=[\p{Ll}\d)\]"”]{2}[.!?])\s+(?=[\p{Lu}"“])/u, parts: 2)
    |> hd()
    |> String.slice(0, 1_000)
  end

  @doc false
  # The beginning, and the sections that there is room for, in the order of the article; what tells how it came about only when there is room left. Or one section alone.
  def text(text, section, chars) do
    [lead | sections] = String.split(text, ~r/\n+(?===[^=])/)

    sections =
      for s <- sections,
          [_, title, body] <- [Regex.run(~r/\A==\s*(.+?)\s*==\s*\n?(.*)\z/s, s)],
          plain(title) not in @never,
          String.trim(body) != "",
          do: {title, headed("## #{title}\n#{body}")}

    if one = section && one(text, section) do
      String.slice(one, 0, chars)
    else
      lead = String.slice(String.trim(lead), 0, chars)

      {later, soon} =
        sections
        |> Enum.with_index()
        |> Enum.split_with(fn {{title, _}, _} ->
          title |> String.downcase() |> String.split() |> Enum.any?(&(&1 in @later))
        end)

      {kept, _} =
        Enum.reduce(soon ++ later, {[], chars - String.length(lead)}, fn {{_, body}, n}, {kept, room} ->
          cond do
            String.length(body) <= room -> {[{n, body} | kept], room - String.length(body)}
            # the first one is cut rather than left out
            kept == [] and room > 500 -> {[{n, String.slice(body, 0, room)}], 0}
            true -> {kept, room}
          end
        end)

      Enum.join([lead | kept |> Enum.sort() |> Enum.map(&elem(&1, 1))], "\n\n")
    end
  end

  # a section of any depth, with those in it
  defp one(text, section) do
    with [_, marks, rest] <- Regex.run(~r/^(={2,6})\s*#{Regex.escape(section)}\s*={2,6}\s*$(.*)\z/imsu, text) do
      [body | _] = String.split(rest, ~r/^={2,#{String.length(marks)}}[^=].*$/mu, parts: 2)
      if String.trim(body) != "", do: headed("## #{section}\n#{String.trim(body)}")
    end
  end

  # headings as in Markdown, by which passages are cut; one with nothing of its own under it would be a passage of nothing
  defp headed(text) do
    ~r/^(={3,6})\s*(.+?)\s*=+\s*$/mu
    |> Regex.replace(text, fn _, marks, title -> "#{String.duplicate("#", String.length(marks))} #{title}" end)
    |> String.replace(~r/^\#{2,6} [^\n]+\n+(?=\#{2,6} )/mu, "")
    |> String.trim()
  end

  # only what the article itself is about has these
  defp known(%{item: item, section: nil}, settings) when item != nil do
    with {:ok, answer} <-
           wikidata(settings, action: "wbgetentities", ids: item, props: "aliases|claims", languages: settings.language) do
      entity = answer["entities"][item] || %{}
      claims = map(entity["claims"])

      links =
        for {property, link} <- @links,
            value <- values(claims[property]),
            id = is_map(value) && value["id"],
            uniq: true,
            do: {id, link}

      with {:ok, names} <- names(links |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.take(@most_links), settings) do
        {:ok,
         %{
           called: for(a <- List.wrap(map(entity["aliases"])[settings.language]), do: a["value"]),
           links: for({id, link} <- links, name = names[id], do: Map.merge(name, %{item: id, link: link})),
           pictures: files(claims["P18"]),
           sounds: files(claims["P51"])
         }}
      end
    end
  end

  defp known(_, _), do: {:ok, %{called: [], links: [], pictures: [], sounds: []}}

  defp names([], _), do: {:ok, %{}}

  defp names(ids, settings) do
    with {:ok, answer} <-
           wikidata(settings,
             action: "wbgetentities",
             ids: Enum.join(ids, "|"),
             props: "labels|descriptions",
             languages: settings.language
           ) do
      {:ok,
       for(
         {id, e} <- answer["entities"],
         name = e["labels"][settings.language]["value"],
         into: %{},
         do: {id, %{name: name, about: e["descriptions"][settings.language]["value"]}}
       )}
    end
  end

  # an empty one comes as a list
  defp map(given), do: if(is_map(given), do: given, else: %{})

  defp values(claims),
    do:
      for(
        %{"rank" => rank, "mainsnak" => %{"datavalue" => %{"value" => value}}} <- List.wrap(claims),
        rank != "deprecated",
        do: value
      )

  # where Wikimedia Commons has the file; each has a licence of its own, which its page there says
  defp files(claims),
    do:
      for(
        name <- claims |> values() |> Enum.take(3),
        is_binary(name),
        do:
          "https://commons.wikimedia.org/wiki/Special:FilePath/#{URI.encode(String.replace(name, " ", "_"), &URI.char_unreserved?/1)}"
      )

  ## Asking

  defp pages(settings, asked, more \\ ""),
    do: api(settings, [prop: "pageprops|description" <> more, ppprop: "wikibase_item|disambiguation"] ++ asked)

  defp api(settings, asked), do: ask(settings, settings.wikipedia, [action: "query"] ++ asked)
  defp wikidata(settings, asked), do: ask(settings, settings.wikidata, asked)

  # One request each `pause` ms over time, whoever asks, and the first few at once: `free` has when the next would be due
  defp pace(%{pause: pause, free: free} = settings) do
    now = System.monotonic_time(:millisecond)
    due = :atomics.get(free, 1)
    next = max(due, now) + pause

    case :atomics.compare_exchange(free, 1, due, next) do
      :ok -> Process.sleep(max(0, next - now - @at_once * pause))
      _ -> pace(settings)
    end
  end

  defp ask(settings, at, asked) do
    pace(settings)

    with {:ok, answer} <-
           HTTP.get("#{at}/w/api.php?#{URI.encode_query([format: "json", formatversion: 2] ++ asked)}",
             agent: @agent,
             timeout: @timeout
           ) do
      case answer do
        %{"error" => %{"info" => why}} -> {:error, "#{URI.parse(at).host}: #{why}"}
        %{} -> {:ok, answer}
        _ -> {:error, "#{URI.parse(at).host} gave no answer"}
      end
    end
  end
end

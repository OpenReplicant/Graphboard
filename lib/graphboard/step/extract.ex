defmodule Graphboard.Step.Extract do
  @moduledoc """
  Finds in texts what nobody has told the graph of: new names, what kind of thing each is, and links between things that the text states (information
  extraction). Cheapest first: `Graphboard.Step.Extract.Names` goes by the signs in the text alone. If there is a model, and the board is for those to whom the
  model may be told (`visibility`), `Graphboard.Step.Extract.Model` decides what is doubtful, says of what kind it is and adds what was missed; without one, what is sure to be
  a name is a `Thing`.

  All that it adds is `provisional`, until a person or a source confirms it, and is tied to the passage it is from: a thing by its mention, a link by
  its `evidence` and `words`. What no passage says any more goes again, unless somebody has used it. What a person has retired is not brought back.

  A name that a thing has already is that thing. One that is written with some of the words of another is kept apart, and linked: `is_like`.

  It needs `write` on a board. Each passage is read once with a model; after a change of model, start it again.
  """
  @behaviour Graphboard.Step
  alias Graphboard.{DB, Graph}
  alias Graphboard.Step.Extract.{Model, Names}

  # kinds that are stated by a source or made by this program, never by a text
  @stated ~w(Thing Turn Folder Table Row Action Discrepancy Question Port Item Attribute Flow Variation Variant Configuration Verification)
  # links that say little more than that both are named
  @vague ~w(refers_to about mentions is_like)
  # a name that is part of so many others tells of none of them that it is meant
  @several 4
  # how many passages a link names at the most as those it is from
  @evidence 10
  @long 120_000

  @doc """
  What to find, or nothing: `:find` is `"names"`, or `"links"` for these too, which takes a model. `:url` (with or without `/v1`) and `:model` of a server with OpenAI's
  `/v1/chat/completions`, and `:key_from`, the environment variable that has its key, if it wants one. `:visibility` (`"public"`): the words of the boards whose passages the model may be
  given, with commas between, or `*` for all. At most `:passage_tokens` (6,000) go to one passage and `:day_tokens` (200,000) to a day.
  """
  def set(opts) do
    opts = opts || []
    given = fn k -> if opts[k] not in [nil, ""], do: opts[k] end
    url = given.(:url)

    settings =
      if find = given.(:find) do
        find in ~w(names links) || raise ArgumentError, "GRAPHBOARD_EXTRACT is names or links"

        if find == "links" and url == nil,
          do: raise(ArgumentError, "links are only found by a model: set GRAPHBOARD_EXTRACT_URL, or find names")

        if url != nil and given.(:model) == nil, do: raise(ArgumentError, "GRAPHBOARD_EXTRACT_MODEL is not set")

        %{
          links: find == "links",
          url: url && url |> String.trim_trailing("/") |> String.replace_suffix("/v1", ""),
          model: given.(:model),
          key_from: given.(:key_from),
          visibility: (given.(:visibility) || "public") |> String.split(",", trim: true) |> Enum.map(&String.trim/1),
          passage: given.(:passage_tokens) || 6_000,
          day: given.(:day_tokens) || 200_000
        }
      end

    Application.put_env(:graphboard, :extract, settings)
  end

  @doc "The settings, or `nil` when nothing is looked for."
  def settings, do: Application.get_env(:graphboard, :extract)

  # what is removed too: what was found in it goes with it
  @impl true
  def wants, do: %{"what" => ["document"], "op" => ["added", "changed", "removed"]}

  @impl true
  def run(changes, step) do
    passages = changes |> Enum.flat_map(&(&1["passages"] || [])) |> Enum.uniq_by(& &1["id"])

    begin = fn ->
      if DB.one("select $1::text::uuid in (select graphboard.may(2)) as may", [step["board"]])["may"] do
        gone(step)
        here(step, settings(), passages)
      else
        {:error, :forbidden}
      end
    end

    with {:ok, {here, passages}} <- DB.as(step["principal"], begin, @long), do: each(passages, here, step)
  end

  defp each([], _, _), do: :ok

  defp each([passage | rest] = left, here, step) do
    case read(passage, here, step) do
      {:ok, _} ->
        each(rest, here, step)

      # The model is away, or has had its day. These come again, and until then they have what is found without it
      {:error, why} ->
        for p <- left, here.model, do: keep(p, alone(p), here, step, nil)
        {:error, why}
    end
  end

  # what is the same for all passages of a board, and those of them that were not read yet
  defp here(step, settings, passages) do
    board = DB.one("select visibility from graphboard.board where id = $1::text::uuid", [step["board"]])

    model =
      if settings.url && (settings.visibility == ["*"] or board["visibility"] in settings.visibility),
        do: settings.model

    kept =
      DB.all(
        """
        select name from graphboard.vocabulary v where name = 'common' or name <> 'concepts' and case
          when exists (select from graphboard.board_vocabulary where board = $1::text::uuid)
          then name in (select vocabulary from graphboard.board_vocabulary where board = $1::text::uuid) else builtin end
        """,
        [step["board"]]
      )
      |> Enum.map(& &1["name"])

    terms =
      DB.all("""
      select name, kind, vocabulary, parent, about,
             (select coalesce(jsonb_agg(jsonb_build_array(e.source, e.target) order by e.source, e.target), '[]') from graphboard.term_ends e where e.relation = t.name) as ends
        from graphboard.term t order by kind, name
      """)

    unread =
      DB.all(
        """
        select p.id from graphboard.passage p join graphboard.document d on d.id = p.document left join graphboard.node a on a.id = d.about
         where p.id = any($1::text[]::uuid[])
           -- what is in a table was stated by it
           and a.type is distinct from 'Table'
           and not exists (select from graphboard.reading r where r.passage = p.id and r.done and r.model = $2)
        """,
        [Enum.map(passages, & &1["id"]), model || ""]
      )
      |> MapSet.new(& &1["id"])

    {%{model: model, terms: terms, offered: offered(terms, kept, settings.links)},
     Enum.filter(passages, &(&1["id"] in unread))}
  end

  # the kinds that the model may choose from
  defp offered(terms, vocabularies, links?) do
    {links, things} =
      terms |> Enum.filter(&(&1["vocabulary"] in vocabularies)) |> Enum.split_with(&(&1["kind"] == "link"))

    things = Enum.reject(things, &(&1["name"] in @stated))
    names = Enum.map(things, & &1["name"])

    links =
      for l <- links,
          links?,
          l["name"] not in @vague,
          ends = Enum.filter(l["ends"], fn ends -> Enum.all?(ends, &(&1 == nil or &1 in names)) end),
          ends != [] or l["ends"] == [] do
        %{l | "ends" => ends}
      end

    things ++ links
  end

  ## A passage

  defp read(passage, %{model: nil} = here, step), do: keep(passage, alone(passage), here, step, %{"tokens" => 0})

  defp read(passage, here, step) do
    with {:ok, key} <- key(settings().key_from),
         {:ok, {passage, row}} <- begin(passage, here, step) do
      server = %{url: settings().url, key: key, model: here.model, most: settings().passage}

      case Model.read(passage, here.offered, server) do
        {:ok, found, tokens} ->
          keep(passage, found, here, step, %{"id" => row, "tokens" => tokens})

        {:unread, why, tokens} ->
          keep(passage, alone(passage), here, step, %{"id" => row, "tokens" => tokens, "why" => why})

        {:error, why, tokens} ->
          DB.as(step["principal"], fn ->
            DB.all("update graphboard.reading set tokens = $2 where id = $1", [row, tokens])
            DB.all("delete from graphboard.reading where id = $1 and tokens = 0", [row])
          end)

          {:error, why}
      end
    end
  end

  defp key(nil), do: {:ok, nil}
  defp key(from), do: if(key = System.get_env(from), do: {:ok, key}, else: {:error, "#{from} is not set"})

  # counted before it is asked, and only if the day has room for it
  defp begin(passage, here, step) do
    %{passage: most, day: day} = settings()
    [%{"n" => had}] = DB.system("select graphboard.tokens_today() as n")

    if had + most > day do
      {:error, "of the #{day} tokens of a day #{had} are used; it goes on after midnight, UTC"}
    else
      DB.as(step["principal"], fn ->
        named = known(Enum.flat_map(maybe(passage), &words/1))
        # what this step took for a thing before, without a model, is to be decided too
        new =
          Enum.reject(maybe(passage), fn m ->
            Enum.any?(words(m), &Enum.any?(named[&1] || [], fn n -> not undecided?(n, step) end))
          end)

        known =
          for n <- Graphboard.Names.in_text(passage["text"]),
              n["board"] == step["board"],
              n["type"] not in @stated,
              do: %{"name" => n["said"], "type" => n["type"]}

        sql =
          "insert into graphboard.reading (passage, board, model, tokens) values ($1::text::uuid, $2::text::uuid, $3, $4) returning id"

        %{"id" => row} = DB.one(sql, [passage["id"], step["board"], here.model, most])
        {Map.merge(passage, %{"maybe" => new, "known" => Enum.uniq(known)}), row}
      end)
    end
  end

  defp maybe(passage), do: passage["maybe"] || Names.in_text(passage["text"])
  defp words(thing), do: Enum.map([thing["name"] | thing["labels"]], &Names.key/1)
  defp undecided?(n, step), do: n["type"] == "Thing" and mine?(n, step)
  defp mine?(n, step), do: n["board"] == step["board"] and n["origin"] == step["name"] and n["status"] == "provisional"

  # without a model: what is sure to be a name, and nothing of its kind
  defp alone(passage) do
    things = for t <- Names.in_text(passage["text"]), t["sure"], do: Map.put(t, "kind", "Thing")
    %{"things" => things, "links" => []}
  end

  # the things that have one of these words, also those that were retired, by word
  defp known(words) do
    DB.all(
      """
      select l.text, n.id, n.type, n.board, n.status, n.origin from graphboard.label l join graphboard.node n on n.id = l.node where l.text = any($1)
      """,
      [Enum.uniq(words)]
    )
    |> Enum.group_by(& &1["text"])
  end

  ## What was found, into the graph

  # `read`: that it was read, or `nil` when it is to be read again
  defp keep(passage, found, here, step, read) do
    DB.as(
      step["principal"],
      fn ->
        case DB.one(
               "select d.uri from graphboard.passage p join graphboard.document d on d.id = p.document where p.id = $1::text::uuid",
               [passage["id"]]
             ) do
          # it was replaced meanwhile, and what took its place is in the stream
          nil -> :gone
          %{"uri" => uri} -> found |> put(passage, uri, here, step) && read && done(read, passage, step)
        end
      end,
      @long
    )
  end

  defp done(%{"id" => id} = read, _, _),
    do:
      DB.all("update graphboard.reading set done = true, tokens = $2, why = $3 where id = $1", [
        id,
        read["tokens"],
        read["why"]
      ])

  defp done(_, passage, step),
    do:
      DB.all("insert into graphboard.reading (passage, board, done) values ($1::text::uuid, $2::text::uuid, true)", [
        passage["id"],
        step["board"]
      ])

  defp put(%{"things" => things, "links" => links}, passage, uri, here, step) do
    board = step["board"]
    ends = Enum.flat_map(links, &[&1["from"], &1["to"]])
    known = known(Enum.flat_map(things, &words/1) ++ Enum.map(ends, &Names.key/1))

    {new, had} =
      things |> Enum.map(&{&1, which(words(&1), known, &1["kind"], step)}) |> Enum.split_with(&(elem(&1, 1) == :new))

    new = for {t, :new} <- new, do: t

    if new != [], do: Graph.put(board, %{"origin" => step["name"], "nodes" => Enum.map(new, &to_add/1)})
    ids = Graph.ids(board, Enum.map(new, &[&1["kind"], Names.key(&1["name"])]))
    new = for t <- new, do: {t, %{"id" => ids[[t["kind"], Names.key(t["name"])]], "type" => t["kind"]}}

    had =
      for {t, %{} = n} <- had,
          do: {t, if(undecided?(n, step) and t["kind"] != "Thing", do: of_kind(n, t["kind"]), else: n)}

    mentioned(passage, board, for({_, n} <- new, do: n["id"]))
    for {t, n} <- new, do: alike(t, n["id"], step)

    by_name = for {t, n} <- new ++ had, w <- words(t), into: %{}, do: {w, n}
    find = fn name -> by_name[Names.key(name)] || which([Names.key(name)], known, nil, step) end

    links =
      for l <- links,
          %{} = a <- [find.(l["from"])],
          %{} = b <- [find.(l["to"])],
          a["id"] != b["id"],
          term = Enum.find(here.offered, &(&1["name"] == l["link"])) do
        if Model.fits?(term, a["type"], b["type"], here.terms),
          do: %{"s" => a["id"], "t" => b["id"], "r" => l["link"], "words" => l["words"]}
      end

    linked(Enum.reject(links, &(&1 in [nil, false])), %{"document" => uri, "passage" => passage["id"]}, step)
    if here.model, do: undone(passage, for({_, n} <- new ++ had, do: n["id"]), step)
    :ok
  end

  defp to_add(t) do
    props = if t["labels"] == [], do: %{}, else: %{"labels" => t["labels"]}

    %{
      "type" => t["kind"],
      "key" => Names.key(t["name"]),
      "name" => t["name"],
      "props" => props,
      "status" => "provisional"
    }
  end

  # The thing that has one of these words. When there are several, and not one alone of this kind on this board, nobody can say which
  defp which(words, known, kind, step) do
    named = words |> Enum.flat_map(&(known[&1] || [])) |> Enum.uniq_by(& &1["id"])
    here = Enum.filter(named, &(&1["board"] == step["board"]))

    cond do
      named == [] -> :new
      # somebody has said that this is no thing, or none to be shown
      Enum.any?(here, &(&1["status"] == "retired")) -> :none
      match?([_], named) -> hd(named)
      true -> with([one] <- Enum.filter(here, &(&1["type"] == kind)), do: one, else: (_ -> :none))
    end
  end

  # it was a `Thing`, and now its kind is known; unless there is one of that kind and key
  defp of_kind(n, kind) do
    DB.one(
      """
      update graphboard.node n set type = $2, updated_at = now() where id = $1::text::uuid
         and not exists (select from graphboard.node o where o.board = n.board and o.type = $2 and o.key = n.key) returning id, type
      """,
      [n["id"], kind]
    ) || n
  end

  defp mentioned(passage, board, ids) do
    DB.all(
      "insert into graphboard.mention (passage, node, board) select $1::text::uuid, x::uuid, $2::text::uuid from unnest($3::text[]) x on conflict do nothing",
      [passage["id"], board, ids]
    )
  end

  # Things of this board that may be the same, by what they are called
  defp alike(t, id, step) do
    name = Names.key(t["name"])
    escaped = String.replace(name, ~r/[\\%_]/, "\\\\\\0")
    parts = for r <- Graphboard.Names.runs(name), r != name, String.length(r) >= 4, do: r

    # a number, a path or an address is like no other
    if name =~ ~r/\A[\p{L} .'’&-]+\z/u do
      found =
        DB.all(
          """
          select n.id, l.text, n.type from graphboard.label l join graphboard.node n on n.id = l.node
           where l.board = $1::text::uuid and l.kind <> 'key' and n.id <> $2::text::uuid and n.status <> 'retired' and (n.type = $3 or 'Thing' in (n.type, $3))
             and (l.text = any($4) or l.text like $5 or l.text like $6) limit 100
          """,
          [step["board"], id, t["kind"], parts, escaped <> " %", "% " <> escaped]
        )
        |> Enum.filter(
          &(like?(name, &1["text"], &1["type"] == t["kind"] and t["kind"] != "Thing") and &1["text"] != name)
        )
        |> Enum.uniq_by(& &1["id"])

      if length(found) < @several,
        do:
          Graph.put(step["board"], %{
            "origin" => step["name"],
            "edges" =>
              for(
                f <- found,
                do: %{"source" => id, "relation" => "is_like", "target" => f["id"], "status" => "provisional"}
              )
          })
    end
  end

  # `Bell` and `Ann Bell`, `Acme` and `Acme Ltd`; and `Ann` and `Ann Bell` only when both are known to be of one kind, or `Flight` would be like `Flight Plan`
  defp like?(a, b, one_kind?) do
    [short, long] = Enum.sort_by([a, b], &String.length/1)

    case String.split(" " <> long <> " ", " " <> short <> " ", parts: 2) do
      [_, ""] ->
        true

      ["", rest] ->
        one_kind? or String.trim(rest) =~ ~r/\A(ltd|limited|inc|llc|plc|gmbh|ag|corp|corporation|company|co)\.?\z/

      _ ->
        false
    end
  end

  # What is there already stays as it is, also what was taken back; one that this step found gets one more passage that says it
  defp linked([], _, _), do: :ok

  defp linked(links, from, step) do
    had =
      DB.all(
        """
        select e.id, e.source as s, e.target as t, e.relation as r, e.status, e.origin, e.board, e.props from graphboard.edge e
          join jsonb_to_recordset($2) as x(s uuid, t uuid, r text) on e.source = x.s and e.target = x.t and e.relation = x.r where e.board = $1::text::uuid
        """,
        [step["board"], links]
      )
      |> Map.new(&{{&1["s"], &1["r"], &1["t"]}, &1})

    new =
      for l <- links, had[{l["s"], l["r"], l["t"]}] == nil do
        props = %{"evidence" => [from], "words" => l["words"]}
        %{"source" => l["s"], "relation" => l["r"], "target" => l["t"], "status" => "provisional", "props" => props}
      end

    if new != [], do: Graph.put(step["board"], %{"origin" => step["name"], "edges" => new})

    for {_, e} <- had,
        mine?(e, step),
        evidence = List.wrap(e["props"]["evidence"]),
        from not in evidence,
        length(evidence) < @evidence do
      DB.all("update graphboard.edge set props = props || $2 where id = $1::text::uuid", [
        e["id"],
        %{"evidence" => evidence ++ [from]}
      ])
    end
  end

  ## What is not so any more

  # nobody but this step has done anything with it
  defp unused do
    """
    n.board = $1::text::uuid and n.origin = $2 and n.status = 'provisional'
      and not exists (select from graphboard.edge e where n.id in (e.source, e.target) and e.origin <> $2 and e.origin not like '%: named in the text')
      and not exists (select from graphboard.document d where d.about = n.id)
      and not exists (select from graphboard.observation o where o.node = n.id) and not exists (select from graphboard.statement s where n.id in (s.node, s.source))
      and not exists (select from graphboard.act a where a.node = n.id)
    """
  end

  # links and things that this step found, and that no passage says any more
  defp gone(step) do
    DB.all(
      """
      delete from graphboard.edge e where e.board = $1::text::uuid and e.origin = $2 and e.status = 'provisional' and jsonb_typeof(e.props -> 'evidence') = 'array'
         and not exists (select from jsonb_array_elements(e.props -> 'evidence') v join graphboard.passage p
               on p.id = case when v ->> 'passage' ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then (v ->> 'passage')::uuid end)
      """,
      [step["board"], step["name"]]
    )

    DB.all(
      "delete from graphboard.node n where #{unused()} and not exists (select from graphboard.mention m where m.node = n.id)",
      [step["board"], step["name"]]
    )
  end

  # what was taken for a thing without the model, in this passage alone, and is none
  defp undone(passage, still, step) do
    DB.all(
      """
      delete from graphboard.node n where #{unused()} and n.type = 'Thing' and n.id <> all($4::text[]::uuid[])
         and exists (select from graphboard.mention m where m.node = n.id and m.passage = $3::text::uuid)
         and not exists (select from graphboard.mention m where m.node = n.id and m.passage <> $3::text::uuid)
      """,
      [step["board"], step["name"], passage["id"], still]
    )
  end
end

defmodule Graphboard.Graph do
  @moduledoc """
  The graph: `add/3`, `recall/3`, `neighbours/3`, `view/4`, `gql/3`, each for a principal, who sees and changes only what they may
  (`Graphboard.DB.as/2`). `docs/spec.md` says what each promises.
  """
  alias Graphboard.{DB, Names}

  @passage 1_200

  @doc """
  Adds to a board (its id), all or nothing:

      %{"origin" => "git", "nodes" => [%{"type" => "Project", "key" => "cascode", "name" => "Cascode", "props" => %{}}],
        "edges" => [%{"source" => ["PullRequest", "Cascode#44"], "relation" => "part_of", "target" => ["Project", "cascode"]}],
        "documents" => [%{"uri" => "...", "title" => "...", "text" => "...", "about" => ["Decision", "S-340"], "said_at" => "2026-12-22"}]}

  A thing is known by its type and key, within the board; an end of a link is `[type, key]` in this board, or the id of any thing that
  the caller can see. What is there already is brought up to date, and what is the same changes nothing. A thing that was
  `confirmed` stays so when it is offered again as `provisional`. The things that a document names, among those known, are
  tied to its passages, and to what the document is `about`.
  """
  def add(principal, board, what) do
    origin = what["origin"] || "unknown"

    DB.as(principal, fn ->
      nodes = nodes(board, List.wrap(what["nodes"]), origin)
      {edges, missing} = edges(board, List.wrap(what["edges"]), origin)
      documents = for d <- List.wrap(what["documents"]), do: document(board, d, origin)
      %{"nodes" => nodes, "edges" => edges, "documents" => Enum.count(documents, & &1), "missing" => missing}
    end)
  end

  defp nodes(_board, [], _origin), do: 0

  defp nodes(board, nodes, origin) do
    # the last word on a thing named twice in one call
    nodes = nodes |> Map.new(&{{&1["type"], &1["key"]}, &1}) |> Map.values()

    DB.all(
      """
      insert into graphboard.node as n (board, type, key, name, props, status, origin)
      select $1::text::uuid, x.type, x.key, coalesce(x.name, x.key), coalesce(x.props, '{}'), coalesce(x.status, 'confirmed'), $3
        from jsonb_to_recordset($2) as x(type text, key text, name text, props jsonb, status text)
      on conflict (board, type, key) do update set name = excluded.name, props = n.props || excluded.props, updated_at = now(),
         status = case when n.status = 'confirmed' and excluded.status = 'provisional' then n.status else excluded.status end
       where (n.name, n.props || excluded.props) is distinct from (excluded.name, n.props)
          or (n.status <> excluded.status and not (n.status = 'confirmed' and excluded.status = 'provisional'))
      returning id
      """,
      [board, nodes, origin]
    )
    |> length()
  end

  defp edges(_board, [], _origin), do: {0, []}

  defp edges(board, edges, origin) do
    ends = edges |> Enum.flat_map(&[&1["source"], &1["target"]]) |> Enum.uniq()
    known = ids(board, ends)
    {whole, missing} = Enum.split_with(edges, &(known[&1["source"]] && known[&1["target"]]))

    rows =
      whole
      |> Enum.map(
        &%{
          "s" => known[&1["source"]],
          "t" => known[&1["target"]],
          "r" => &1["relation"],
          "p" => &1["props"] || %{},
          "u" => &1["status"] || "confirmed"
        }
      )
      |> Enum.uniq_by(&{&1["s"], &1["r"], &1["t"]})

    {link(board, rows, origin),
     missing |> Enum.flat_map(&[&1["source"], &1["target"]]) |> Enum.reject(&known[&1]) |> Enum.uniq()}
  end

  defp link(_board, [], _origin), do: 0

  defp link(board, rows, origin) do
    DB.all(
      """
      insert into graphboard.edge as e (board, source, target, relation, props, status, origin)
      select $1::text::uuid, s::uuid, t::uuid, r, p, u, $3 from jsonb_to_recordset($2) as x(s text, t text, r text, p jsonb, u text)
      on conflict (source, relation, target) do update set props = e.props || excluded.props, status = 'confirmed'
       where e.props || excluded.props <> e.props or (e.status = 'provisional' and excluded.status = 'confirmed')
      returning id
      """,
      [board, rows, origin]
    )
    |> length()
  end

  defp ids(board, ends) do
    pairs = for [type, key] <- ends, do: %{"t" => type, "k" => key}

    named =
      DB.all(
        "select n.id, n.type, n.key from jsonb_to_recordset($2) as x(t text, k text) join graphboard.node n on n.board = $1::text::uuid and n.type = x.t and n.key = x.k",
        [board, pairs]
      )

    given = for id when is_binary(id) <- ends, uuid?(id), into: %{}, do: {id, id}
    for n <- named, into: given, do: {[n["type"], n["key"]], n["id"]}
  end

  defp document(board, %{"uri" => uri, "text" => text} = d, origin) do
    hash = :sha256 |> :crypto.hash([d["title"] || "", 0, text]) |> Base.encode16(case: :lower)

    changed =
      DB.one(
        """
        insert into graphboard.document as d (board, uri, title, hash, said_at) values ($1::text::uuid, $2, $3, $4, $5::text::timestamptz)
        on conflict (board, uri) do update set title = excluded.title, hash = excluded.hash, said_at = excluded.said_at where d.hash <> excluded.hash
        returning id
        """,
        [board, uri, d["title"] || "", hash, d["said_at"]]
      )

    with %{"id" => id} <- changed do
      DB.all("delete from graphboard.passage where document = $1::text::uuid", [id])
      about = d["about"] && ids(board, [d["about"]])[d["about"]]

      for {piece, n} <- text |> passages() |> Enum.with_index() do
        %{"id" => passage} =
          DB.one(
            "insert into graphboard.passage (board, document, n, text) values ($1::text::uuid, $2::text::uuid, $3, $4) returning id",
            [board, id, n, piece]
          )

        named = piece |> Names.in_text() |> Enum.map(& &1["id"]) |> Enum.reject(&(&1 == about))
        mentioned = if about, do: [about | named], else: named

        DB.all(
          "insert into graphboard.mention (passage, node, board) select $1::text::uuid, x::uuid, $3::text::uuid from unnest($2::text[]) x on conflict do nothing",
          [passage, mentioned, board]
        )

        # where a source has stated how the two are linked, that stands
        if about, do: link(board, unlinked(about, named), origin <> ": named in the text")
      end

      id
    end
  end

  defp unlinked(about, named) do
    had =
      DB.all("select target from graphboard.edge where source = $1::text::uuid and target = any($2::text[]::uuid[])", [
        about,
        named
      ])
      |> MapSet.new(& &1["target"])

    for id <- named, id not in had, do: %{"s" => about, "t" => id, "r" => "mentions", "p" => %{}, "u" => "provisional"}
  end

  @doc false
  # a text in pieces of about 1,200 characters, cut where a paragraph, else a sentence, ends
  def passages(text) do
    text
    |> String.split(~r/\n\s*\n/)
    |> Enum.flat_map(fn p -> if String.length(p) > @passage, do: String.split(p, ~r/(?<=[.!?;|])\s+/), else: [p] end)
    |> Enum.flat_map(fn p ->
      if String.length(p) > 2 * @passage,
        do: p |> String.graphemes() |> Enum.chunk_every(@passage) |> Enum.map(&Enum.join/1),
        else: [p]
    end)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.chunk_while(
      "",
      fn p, acc ->
        if acc != "" and String.length(acc) + String.length(p) > @passage,
          do: {:cont, acc, p},
          else: {:cont, String.trim(acc <> "\n" <> p)}
      end,
      fn
        "" -> {:cont, nil}
        acc -> {:cont, acc, nil}
      end
    )
  end

  @doc """
  The passages that fit `query` best, and the things it names. Two rankings are joined (reciprocal rank): the words in common, and the
  passages on what the query names. Options: `:boards` (names; all that the caller may read), `:limit` (8).
  """
  def recall(principal, query, opts \\ []) do
    DB.as(principal, fn ->
      named = Names.in_text(query)

      passages =
        DB.all(
          """
          with q as (select nullif(replace(plainto_tsquery('english', $1)::text, '&', '|'), '')::tsquery as q),
          p as (select p.* from graphboard.passage p join graphboard.board b on b.id = p.board where $3::text[] is null or b.name = any($3)),
          words as (select p.id, row_number() over (order by ts_rank_cd(p.words, q.q, 1) desc, p.id) as r from p, q where p.words @@ q.q limit 60),
          things as (select p.id, row_number() over (order by count(*) desc, max(d.said_at) desc nulls last, p.id) as r
                       from p join graphboard.mention m on m.passage = p.id join graphboard.document d on d.id = p.document
                      where m.node = any($2::text[]::uuid[]) group by p.id limit 60),
          best as (select id, sum(1.0 / (20 + r)) as score from (select * from words union all select * from things) x group by id order by 2 desc, 1 limit $4)
          select p.id, p.text, d.title, d.uri, d.said_at, b.name as board, best.score::float8 as score
            from best join graphboard.passage p on p.id = best.id join graphboard.document d on d.id = p.document join graphboard.board b on b.id = p.board
           order by best.score desc, p.id
          """,
          [query, Enum.map(named, & &1["id"]), opts[:boards], opts[:limit] || 8]
        )

      %{"named" => named, "passages" => passages}
    end)
  end

  @doc """
  What is linked to the things `ids`, up to `:hops` (1, at most 4) links away and `:limit` (200) things, nearest first:
  `%{"nodes" => [%{..., "distance"}], "edges" => [...]}`. `spread` on a link is how much of a thing's activation it passes on.
  """
  def neighbours(principal, ids, opts \\ []) do
    DB.as(principal, fn -> around(ids, min(opts[:hops] || 1, 4), min(opts[:limit] || 200, 5_000)) end)
  end

  defp around(ids, hops, limit) do
    start = for id <- Enum.uniq(ids), uuid?(id), into: %{}, do: {String.downcase(id), 0}

    distance =
      Enum.reduce_while(1..hops//1, {start, Map.keys(start)}, fn hop, {seen, edge} ->
        next =
          "select distinct x.id from (select target as id from graphboard.edge where source = any($1::text[]::uuid[]) and status <> 'retired' union all select source from graphboard.edge where target = any($1::text[]::uuid[]) and status <> 'retired') x join graphboard.node n on n.id = x.id limit $2"
          |> DB.all([edge, limit + map_size(seen)])
          |> Enum.map(& &1["id"])
          |> Enum.reject(&is_map_key(seen, &1))
          |> Enum.take(max(limit - map_size(seen), 0))

        seen = for id <- next, into: seen, do: {id, hop}
        if next == [], do: {:halt, {seen, []}}, else: {:cont, {seen, next}}
      end)
      |> elem(0)

    all = Map.keys(distance)

    nodes =
      DB.all(
        "select id, type, key, name, props, status, origin, board, updated_at from graphboard.node where id = any($1::text[]::uuid[])",
        [all]
      )

    edges =
      DB.all(
        "select e.id, e.source, e.target, e.relation, e.status, e.origin, e.board, t.spread from graphboard.edge e join graphboard.term t on t.name = e.relation where e.source = any($1::text[]::uuid[]) and e.target = any($1::text[]::uuid[]) and e.status <> 'retired'",
        [all]
      )

    %{
      "nodes" =>
        nodes |> Enum.map(&Map.put(&1, "distance", distance[&1["id"]])) |> Enum.sort_by(&{&1["distance"], &1["name"]}),
      "edges" => edges
    }
  end

  @doc """
  A question to the graph, answered as text for a model's context. `"about"` takes `"ids"` (or `"text"`, whose names it looks up)
  and tells of each what it is, what it is linked to, and the newest words on it, each with where it is from. `"max"` (4,000) caps
  the characters; what no longer fits is left out whole, from the end.
  """
  def view(principal, name, params, _opts \\ [])

  def view(principal, "about", params, _opts) do
    max = params["max"] || 4_000

    DB.as(principal, fn ->
      ids = params["ids"] || params["text"] |> to_string() |> Names.in_text() |> Enum.map(& &1["id"]) |> Enum.take(5)
      %{"nodes" => nodes, "edges" => edges} = around(ids, 1, 200)
      by_id = Map.new(nodes, &{&1["id"], &1})

      blocks = for id <- ids, n = by_id[String.downcase(id)], do: about(n, edges, by_id)

      {text, _} =
        Enum.reduce(blocks, {"", max}, fn b, {text, left} ->
          if String.length(b) + 2 <= left, do: {text <> b <> "\n\n", left - String.length(b) - 2}, else: {text, 0}
        end)

      %{"text" => String.trim(text), "ids" => ids}
    end)
  end

  def view(_principal, name, _params, _opts), do: {:error, "there is no view #{name}"}

  defp about(n, edges, by_id) do
    links =
      edges
      |> Enum.filter(&(n["id"] in [&1["source"], &1["target"]]))
      |> Enum.group_by(&{&1["relation"], &1["source"] == n["id"]})
      |> Enum.map(fn {{relation, out?}, es} ->
        names =
          es
          |> Enum.map(&by_id[if(out?, do: &1["target"], else: &1["source"])])
          |> Enum.sort_by(& &1["updated_at"], {:desc, DateTime})
          |> Enum.map(&label/1)

        more = length(names) - 8

        "- #{if out?, do: "", else: "is what "}#{if out?, do: String.replace(relation, "_", " ") <> ": ", else: ""}#{names |> Enum.take(8) |> Enum.join("; ")}#{if more > 0, do: "; and #{more} more", else: ""}#{if out?, do: "", else: " " <> String.replace(relation, "_", " ")}"
      end)

    said =
      DB.all(
        "select p.text, d.uri, d.said_at from graphboard.mention m join graphboard.passage p on p.id = m.passage join graphboard.document d on d.id = p.document where m.node = $1::text::uuid order by d.said_at desc nulls last, p.n limit 2",
        [n["id"]]
      )
      |> Enum.map(fn p ->
        "> #{p["text"] |> String.replace("\n", " ") |> String.slice(0, 500)} (#{p["uri"]}#{if p["said_at"], do: ", " <> Calendar.strftime(p["said_at"], "%Y-%m-%d"), else: ""})"
      end)

    title = if n["props"]["title"], do: ": " <> n["props"]["title"], else: ""
    Enum.join(["**#{n["name"]}** (#{n["type"]})#{title}" | links ++ said], "\n")
  end

  defp label(%{"name" => name, "props" => %{"title" => title}}), do: "#{name} (#{String.slice(title, 0, 90)})"
  defp label(%{"name" => name}), do: name

  @doc "A graph query in pgGraph's part of GQL, over an index that follows the tables by some seconds (`Graphboard.Index`). Start from an `id`: a name is looked for in every thing."
  def gql(principal, query, params \\ %{}) do
    DB.as(principal, fn ->
      "select row from graph.gql($1, params => $2) limit 1000" |> DB.all([query, params]) |> Enum.map(& &1["row"])
    end)
  end

  @doc "All of the boards named, for a page to draw: the things that are most linked, up to `:limit` (3,000), and the links between them."
  def picture(principal, opts \\ []) do
    DB.as(principal, fn ->
      nodes =
        DB.all(
          """
          select n.id, n.type, n.key, n.name, n.status, n.props->>'title' as title, b.name as board, coalesce(e.c, 0) as links
            from graphboard.node n join graphboard.board b on b.id = n.board
            left join (select id, count(*) as c from (select source as id from graphboard.edge union all select target from graphboard.edge) x group by id) e on e.id = n.id
           where n.status <> 'retired' and ($1::text[] is null or b.name = any($1)) order by links desc, n.id limit $2
          """,
          [opts[:boards], min(opts[:limit] || 3_000, 20_000)]
        )

      ids = Enum.map(nodes, & &1["id"])

      %{
        "nodes" => nodes,
        "edges" =>
          DB.all(
            "select id, source, target, relation, status from graphboard.edge where source = any($1::text[]::uuid[]) and target = any($1::text[]::uuid[]) and status <> 'retired'",
            [ids]
          )
      }
    end)
  end

  @doc "These things and links, by id, as `picture/2` gives them: what a page adds when they change. Those that are gone are absent."
  def things(principal, nodes, edges) do
    DB.as(principal, fn ->
      %{
        "nodes" =>
          DB.all(
            """
            select n.id, n.type, n.key, n.name, n.status, n.props->>'title' as title, b.name as board
              from graphboard.node n join graphboard.board b on b.id = n.board where n.id = any($1::text[]::uuid[]) and n.status <> 'retired'
            """,
            [nodes]
          ),
        "edges" =>
          DB.all(
            "select id, source, target, relation, status from graphboard.edge where id = any($1::text[]::uuid[]) and status <> 'retired'",
            [edges]
          )
      }
    end)
  end

  @doc "The passages that name a thing, the newest first."
  def said(principal, id, limit \\ 5) do
    DB.as(principal, fn ->
      DB.all(
        """
        select p.text, d.uri, d.title, d.said_at from graphboard.mention m join graphboard.passage p on p.id = m.passage
          join graphboard.document d on d.id = p.document where m.node = $1::text::uuid order by d.said_at desc nulls last, p.n limit $2
        """,
        [id, limit]
      )
    end)
  end

  @doc "The kinds of things and links there are."
  def terms(principal),
    do:
      DB.as(principal, fn ->
        DB.all(
          "select name, kind, parent, source, target, spread::float8 as spread, iri, about from graphboard.term order by kind, name"
        )
      end)

  defp uuid?(id), do: is_binary(id) and id =~ ~r/\A[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z/
end

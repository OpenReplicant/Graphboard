defmodule Graphboard.Graph do
  @moduledoc """
  The graph: `add/3`, `recall/3`, `neighbours/3`, `view/4`, `gql/3`, each for a principal, who sees and changes only what they may
  (`Graphboard.DB.as/2`). `docs/spec.md` says what each promises.
  """
  alias Graphboard.{Access, Action, DB, Embedder, Embedding, Grader, Names}

  # how recall ranks: the least and most that each number may be, and what it is when nobody says
  @ranking %{
    "k1" => {0, 10, 1.2},
    "b" => {0, 1, 0.75},
    "rrf_k" => {1, 1_000, 20},
    "depth" => {1, 1_000, 60},
    "common" => {1, 100_000, 60},
    "words" => {0, 100, 1},
    "names" => {0, 100, 1},
    "alike" => {0, 100, 1},
    "graded" => {0, 100, 0},
    "graded_k" => {1, 1_000, 5}
  }
  # the most that is read of a heading, which is kept with each passage under it, and of a question
  @heading 200
  @question 4_000
  # the most things that are asked for at once, by a walk and by a view
  @starts 5_000
  @viewed 100
  # the properties that a view shows in a place of their own, or that its sources show
  @shown ~w(title labels date url)
  # how many links away a walk along links of one kind may go
  @far 20

  @doc """
  Adds to a board (its id), all or nothing:

      %{"origin" => "git", "nodes" => [%{"type" => "Project", "key" => "cascode", "name" => "Cascode", "props" => %{}}],
        "edges" => [%{"source" => ["PullRequest", "Cascode#44"], "relation" => "part_of", "target" => ["Project", "cascode"]}],
        "documents" => [%{"uri" => "...", "title" => "...", "text" => "...", "about" => ["Decision", "S-340"], "said_at" => "2026-12-22"}]}

  A thing is known by its type and key, within the board; an end of a link is `[type, key]` in this board, or the id of any thing that
  the caller can see. A link may say when it is so, `"valid_from"` and `"valid_to"` (`"infinity"` takes the end away again). What is there already is brought up to date, and what is the same changes nothing. A thing that was
  `confirmed` stays so when it is offered again as `provisional`. The things that a document names, among those known, are
  tied to its passages, and to what the document is `about`.
  """
  # a book of a thousand pages takes half a minute
  def add(principal, board, what), do: DB.as(principal, fn -> put(board, what) end, 120_000)

  @doc false
  # as `add/3`, inside `Graphboard.DB.as/2`
  def put(board, what) do
    origin = what["origin"] || "unknown"
    nodes = nodes(board, List.wrap(what["nodes"]), origin)
    {edges, missing} = edges(board, List.wrap(what["edges"]), origin)
    documents = for d <- List.wrap(what["documents"]), do: document(board, d, origin)
    %{"nodes" => nodes, "edges" => edges, "documents" => Enum.count(documents, & &1), "missing" => missing}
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
      returning id, xmax = 0 as new, props ? 'labels' as called
      """,
      [board, nodes, origin]
    )
    # or one that may be called something new
    |> tap(fn rows -> rows |> Enum.filter(&(&1["new"] or &1["called"])) |> Enum.map(& &1["id"]) |> named_before() end)
    |> length()
  end

  # what was written before a thing was known may name it already
  defp named_before([]), do: :ok

  defp named_before(ids) do
    DB.all("select graphboard.named_before($1::text[]::uuid[])", [ids])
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
          "u" => &1["status"] || "confirmed",
          "vf" => &1["valid_from"],
          "vt" => &1["valid_to"]
        }
      )
      |> Enum.uniq_by(&{&1["s"], &1["r"], &1["t"]})

    {link(board, rows, origin),
     missing |> Enum.flat_map(&[&1["source"], &1["target"]]) |> Enum.reject(&known[&1]) |> Enum.uniq()}
  end

  defp link(_board, [], _origin), do: 0

  # `retired` takes a link back: one that is not there is not made for that, and its props stay. What is stated (`confirmed`) later
  # brings it back; what is only guessed (`provisional`) does not.
  defp link(board, rows, origin) do
    # the row that is put in has none for `infinity` as for what is not told, so the two are told apart by what was asked
    ends =
      "case when exists (select from jsonb_to_recordset($2) as y(s uuid, t uuid, r text, vt text) where (y.s, y.t, y.r, y.vt) = (e.source, e.target, e.relation, 'infinity')) then null else coalesce(excluded.valid_to, e.valid_to) end"

    DB.all(
      """
      insert into graphboard.edge as e (board, source, target, relation, props, status, origin, valid_from, valid_to)
      select $1::text::uuid, s::uuid, t::uuid, r, p, u, $3, vf, nullif(vt, 'infinity')
        from jsonb_to_recordset($2) as x(s text, t text, r text, p jsonb, u text, vf timestamptz, vt timestamptz)
       where u <> 'retired' or exists (select from graphboard.edge o where o.board = $1::text::uuid and o.source = x.s::uuid
                                          and o.target = x.t::uuid and o.relation = x.r)
      on conflict (source, relation, target, board) do update set
         props = case when excluded.status = 'retired' then e.props else e.props || excluded.props end,
         status = case when excluded.status = 'provisional' then e.status else excluded.status end,
         valid_from = coalesce(excluded.valid_from, e.valid_from), valid_to = #{ends}
       where (excluded.status <> 'retired' and e.props || excluded.props <> e.props)
          or excluded.valid_from <> e.valid_from or (excluded.valid_from is not null and e.valid_from is null) or #{ends} is distinct from e.valid_to
          or (excluded.status <> 'provisional' and e.status <> excluded.status)
      returning id
      """,
      [board, rows, origin]
    )
    |> length()
  end

  @doc false
  def ids(board, ends) do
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

    about = d["about"] && ids(board, [d["about"]])[d["about"]]

    changed =
      DB.one(
        """
        insert into graphboard.document as d (board, uri, title, hash, said_at, about) values ($1::text::uuid, $2, $3, $4, $5::text::timestamptz, $6::text::uuid)
        on conflict (board, uri) do update set title = excluded.title, hash = excluded.hash, said_at = excluded.said_at, about = excluded.about
          -- the same words are to be read again when what they are about was forgotten and has come back
          where d.hash <> excluded.hash or (excluded.about is not null and d.about is distinct from excluded.about)
        returning id
        """,
        [board, uri, d["title"] || "", hash, d["said_at"], about]
      )

    with %{"id" => id} <- changed do
      now =
        for {{above, piece, place}, n} <- text |> passages() |> Enum.with_index(),
            do: %{
              n: n,
              head: Enum.join([String.slice(d["title"] || "", 0, @heading), above], " "),
              text: piece,
              place: place
            }

      for %{n: n, head: head, text: piece, place: place} <- keep(id, about, now) do
        %{"id" => passage} =
          DB.one(
            "insert into graphboard.passage (board, document, n, head, text, place) values ($1::text::uuid, $2::text::uuid, $3, $4, $5, $6) returning id",
            [board, id, n, head, piece, place]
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

  # Of a document that changed, the passages that say what they said stay, with their vectors and what they name; the others go. What is new.
  defp keep(document, about, now) do
    had =
      DB.all(
        """
        select p.id, p.n, p.head, p.text, p.place from graphboard.passage p
         where p.document = $1::text::uuid and ($2::text is null or exists (select from graphboard.mention m where m.passage = p.id and m.node = $2::text::uuid))
         order by p.n
        """,
        [document, about]
      )
      |> Enum.group_by(&{&1["head"], &1["text"], &1["place"]})

    {new, {_, kept}} =
      Enum.flat_map_reduce(now, {had, []}, fn p, {had, kept} ->
        case had[{p.head, p.text, p.place}] do
          [%{"id" => id} | rest] ->
            {[], {Map.put(had, {p.head, p.text, p.place}, rest), [%{"id" => id, "n" => p.n} | kept]}}

          _ ->
            {[p], {had, kept}}
        end
      end)

    DB.all("delete from graphboard.passage where document = $1::text::uuid and id <> all($2::text[]::uuid[])", [
      document,
      Enum.map(kept, & &1["id"])
    ])

    # by way of numbers that none has, since two passages may not have one number even for a moment
    DB.all("update graphboard.passage set n = -1 - n where document = $1::text::uuid", [document])

    DB.all(
      "update graphboard.passage p set n = x.n from jsonb_to_recordset($1) as x(id uuid, n int) where p.id = x.id",
      [kept]
    )

    new
  end

  defp unlinked(about, named) do
    had =
      DB.all(
        """
        select target from graphboard.edge where source = $1::text::uuid and target = any($2::text[]::uuid[])
        -- that a whole names its parts says nothing
        union select source from graphboard.edge where target = $1::text::uuid and source = any($2::text[]::uuid[]) and relation = 'part_of'
        -- and what a part of it is linked to is said better there
        union select e.target from graphboard.edge p join graphboard.edge e on e.source = p.source
               where p.target = $1::text::uuid and p.relation = 'part_of' and e.target = any($2::text[]::uuid[])
        """,
        [about, named]
      )
      |> MapSet.new(& &1["target"])

    for id <- named, id not in had, do: %{"s" => about, "t" => id, "r" => "mentions", "p" => %{}, "u" => "provisional"}
  end

  @doc false
  # A text in pieces of about 1,200 characters, each `{the headings above it, the piece, where it stands}`. A form feed begins a new
  # page, as programs that write pages have it; where a text has pages, a piece stands on a page, else below its headings. A heading
  # begins a new piece; else a piece ends where a paragraph does, or, in a long one, a line, or in a long line a sentence.
  def passages(text) do
    case String.split(text, "\f") do
      [text] ->
        for {above, piece} <- sections(text), do: {above, piece, above}

      pages ->
        for {page, n} <- Enum.with_index(pages, 1), {above, piece} <- sections(page), do: {above, piece, "page #{n}"}
    end
  end

  defp sections(text) do
    text
    |> String.split(~r/\n(?=\#{1,6} )/)
    |> Enum.flat_map_reduce([], fn section, above ->
      above =
        case Regex.run(~r/\A(\#{1,6}) +(.+)/, section) do
          [_, marks, title] ->
            Enum.take_while(above, fn {depth, _} -> depth < String.length(marks) end) ++
              [{String.length(marks), String.slice(title, 0, @heading)}]

          nil ->
            above
        end

      {for(piece <- pieces(section), do: {Enum.map_join(above, " > ", &elem(&1, 1)), piece}), above}
    end)
    |> elem(0)
  end

  defp pieces(section) do
    most = Application.get_env(:graphboard, :passage_chars, 1_200)

    [~r/\n\s*\n/, ~r/\n/, ~r/(?<=[.!?;|])\s+/]
    |> Enum.reduce([section], fn cut, parts ->
      Enum.flat_map(parts, &if(String.length(&1) > most, do: String.split(&1, cut), else: [&1]))
    end)
    |> Enum.flat_map(fn p ->
      if String.length(p) > 2 * most,
        do: p |> String.graphemes() |> Enum.chunk_every(most) |> Enum.map(&Enum.join/1),
        else: [p]
    end)
    |> Enum.reject(&(String.trim(&1) == ""))
    |> Enum.chunk_while(
      nil,
      fn
        p, nil -> {:cont, p}
        p, acc when byte_size(acc) + byte_size(p) > most -> {:cont, String.trim(acc), p}
        p, acc -> {:cont, acc <> "\n" <> p}
      end,
      fn
        nil -> {:cont, nil}
        acc -> {:cont, String.trim(acc), nil}
      end
    )
  end

  @doc """
  Forgets things (`"nodes"`: `[type, key]`), with their links, links alone (`"edges"`: their ids), and documents (`"documents"`: their `uri`s) of a board; `"all" => true`
  forgets the board itself, which takes `manage`. `"properties"` (`[type, key, property]`) forgets one thing that was so of a thing, with all it was before and
  what was proposed and done under that name (`note about them`). The change log keeps that something of this kind was there and was removed, not what it
  was. A thing that a document is about is another thing: forget it too, if its name should go.
  """
  def forget(principal, board, %{"all" => true}) do
    DB.as(principal, fn ->
      if DB.all("delete from graphboard.board where name = $1 and id in (select graphboard.may(3)) returning id", [
           board
         ]) == [],
         do: {:error, :forbidden},
         else: :ok
    end)
  end

  def forget(principal, board, what) do
    DB.as(principal, fn ->
      case DB.one("select id, id in (select graphboard.may(2)) as write from graphboard.board where name = $1", [board]) do
        nil ->
          {:error, :not_found}

        %{"write" => false} ->
          {:error, :forbidden}

        %{"id" => id} ->
          nodes = id |> ids(List.wrap(what["nodes"])) |> Map.values()
          unlink(id, List.wrap(what["documents"]))

          %{
            "properties" =>
              for [type, key, property] <- List.wrap(what["properties"]),
                  node = ids(id, [[type, key]])[[type, key]],
                  reduce: 0 do
                n ->
                  n +
                    DB.one("select graphboard.forget_property($1::text::uuid, $2::text::uuid, $3) as n", [
                      id,
                      node,
                      property
                    ])["n"]
              end,
            "edges" =>
              length(
                DB.all(
                  "delete from graphboard.edge where board = $1::text::uuid and id = any($2::text[]::uuid[]) returning id",
                  [id, what["edges"] |> List.wrap() |> Enum.filter(&uuid?/1)]
                )
              ),
            "nodes" =>
              length(
                DB.all(
                  "delete from graphboard.node where board = $1::text::uuid and id = any($2::text[]::uuid[]) returning id",
                  [id, nodes]
                )
              ),
            "documents" =>
              length(
                DB.all("delete from graphboard.document where board = $1::text::uuid and uri = any($2) returning id", [
                  id,
                  List.wrap(what["documents"])
                ])
              )
          }
      end
    end)
  end

  # the links that were only drawn because these documents name something
  defp unlink(board, documents) do
    DB.all(
      """
      with gone as (select id, about from graphboard.document where board = $1::text::uuid and uri = any($2))
      delete from graphboard.edge e using gone g
       where e.board = $1::text::uuid and e.source = g.about and e.status = 'provisional' and e.origin like '%: named in the text'
         and not exists (select from graphboard.document d join graphboard.passage p on p.document = d.id join graphboard.mention m on m.passage = p.id
                          where d.about = e.source and m.node = e.target and d.id not in (select id from gone))
      """,
      [board, documents]
    )
  end

  @doc """
  The passages that fit `query` best, and the things it names. Rankings are joined (reciprocal rank): the words in common; the
  passages on what the query names, above all those whose document is about it; and, when there is an embedder that answers in time
  (`Graphboard.Embedder`), those that are most like it. Options: `:boards` (names; all that the caller may read),
  `:visibility` (only boards that are for these: `["public"]`; what is named is then of those too), `:limit` (8),
  `:per_document` (the most passages of one document; no bound without it. 1 suits short documents, such as what was said in a conversation),
  and `:ranking`, for whoever compares ways to rank: a map of any of `"k1"` (1.2) and `"b"` (0.75), BM25's numbers for a word that is repeated and for a
  long passage; `"rrf_k"` (20), how little the first places count above the later ones when the rankings are joined; `"depth"` (60), how many places of
  each ranking count; `"common"` (60), in how many passages a name may be and still tell which are meant; and `"words"`, `"names"` and `"alike"` (1 each), how
  much each of the rankings counts beside the others, 0 for not at all. `"graded"` (0) is how many of the first places are read once more, each beside
  the question, by a grader (`Graphboard.Grader`), whose order is then joined with this one; `"graded_k"` (5) is `"rrf_k"` of that. Without a grader
  that answers in time, the order stays.
  Of the question the first 4,000 characters are read.
  """
  def recall(principal, query, opts \\ []) do
    with {:ok, ranking} <- ranking(opts[:ranking] || %{}), do: recall(principal, query, opts, ranking)
  end

  defp ranking(%{} = given) do
    wrong =
      for {k, v} <- given,
          not match?(%{^k => {least, most, _}} when is_number(v) and v >= least and v <= most, @ranking),
          do: k

    whole = for k <- ~w(rrf_k depth common graded graded_k), v = given[k], not is_integer(v), do: k

    if wrong ++ whole == [],
      do: {:ok, Map.new(@ranking, fn {k, {_, _, usual}} -> {k, given[k] || usual} end)},
      else:
        {:error,
         "ranking has k1 (0 to 10), b (0 to 1), words, names and alike (0 to 100), and as whole numbers rrf_k, graded_k, depth (1 to 1000), graded (0 to 100) and common"}
  end

  defp ranking(_), do: {:error, "ranking is a map of numbers"}

  defp recall(principal, query, opts, ranking) do
    query = String.slice(query, 0, @question)
    # before the transaction, which would hold a connection while it waits
    vector = Embedder.question(query)
    limit = opts[:limit] || 8
    graded = if Grader.url(), do: ranking["graded"], else: 0
    opts = Keyword.put(opts, :limit, max(limit, graded))

    with {:ok, %{"passages" => passages} = found} <- found(principal, query, opts, ranking, vector) do
      # and this one after it, for the same reason
      {:ok, %{found | "passages" => passages |> graded(query, graded, ranking["graded_k"]) |> Enum.take(limit)}}
    end
  end

  # the first `most` in the order that joins their own with the grader's
  defp graded(passages, _, 0, _), do: passages

  defp graded(passages, query, most, k) do
    {first, rest} = Enum.split(passages, most)

    case Grader.grades(query, Enum.map(first, & &1["text"])) do
      nil ->
        passages

      grades ->
        first
        |> Enum.zip(grades)
        |> Enum.with_index(1)
        |> Enum.sort_by(fn {{_, grade}, _} -> -grade end)
        |> Enum.with_index(1)
        |> Enum.map(fn {{{passage, _}, own}, by_grade} ->
          {%{passage | "score" => 1 / (k + own) + 1 / (k + by_grade)}, own}
        end)
        |> Enum.sort_by(fn {passage, own} -> {-passage["score"], own} end)
        |> Enum.map(&elem(&1, 0))
        |> Kernel.++(rest)
    end
  end

  defp found(principal, query, opts, ranking, vector) do
    DB.as(principal, fn ->
      boards = Access.among(opts[:boards], opts[:visibility])
      named = query |> Names.in_text() |> Enum.filter(&(opts[:visibility] == nil or &1["on"] in boards))
      alike = if vector, do: alike(vector, boards, ranking["depth"]), else: []

      passages =
        DB.all(
          """
          with q as (select nullif(replace(plainto_tsquery('english', $1)::text, '&', '|'), '')::tsquery as q),
          p as (select p.* from graphboard.passage p join graphboard.board b on b.id = p.board where $3::text[] is null or b.name = any($3)),
          -- BM25: a rare word counts for more, a repeated one for little more, and a long passage has to earn it
          hits as (select p.id, length(p.words) as len, w.lexeme, cardinality(w.positions) as tf
                     from p, q, unnest(p.words) w where p.words @@ q.q and w.lexeme = any(tsvector_to_array(to_tsvector('english', $1)))),
          rare as (select lexeme, ln(1 + (n - count(*) + 0.5) / (count(*) + 0.5)) as idf from hits, (select count(*) as n from p) c group by lexeme, n),
          words as (select id, row_number() over (order by sum(idf * tf * ($7::float8 + 1) / (tf + $7::float8 * (1 - $8::float8 + $8::float8 * len / avg))) desc, id) as r
                      from hits join rare using (lexeme), (select greatest(avg(length(words)), 1) as avg from p) l group by id order by 2 limit $10),
          -- a name that is in very many passages tells nothing about which is meant
          telling as (select t.id from unnest($2::text[]::uuid[]) t(id)
                       where (select count(*) from (select from graphboard.mention m where m.node = t.id limit $11::int + 1) x) <= $11::int),
          things as (select p.id, row_number() over (order by coalesce(bool_or(d.about = m.node), false) desc, count(*) desc, max(d.said_at) desc nulls last, p.id) as r
                       from p join graphboard.mention m on m.passage = p.id join graphboard.document d on d.id = p.document
                      where m.node in (select id from telling) group by p.id order by 2 limit $10),
          -- what is about a thing that was named counts twice
          ours as (select p.id, row_number() over (order by p.n, p.id) as r from p join graphboard.document d on d.id = p.document
                    where d.about = any($2::text[]::uuid[]) and p.n < 3 order by 2 limit $10),
          fits as (select id, sum(w / ($9::int + r)) as score from (select id, r, $12::float8 as w from words union all select id, r, $13::float8 from things
                     union all select id, r, $13::float8 from ours
                     union all select p.id, a.r, $14::float8 from unnest($5::text[]) with ordinality a(id, r) join p on p.id = a.id::uuid) x where w > 0 group by id),
          best as (select id, score from (select f.*, row_number() over (partition by p.document order by f.score desc, f.id) as nth from fits f join p using (id)) y
                    where $6::int is null or nth <= $6 order by score desc, id limit $4)
          select p.id, p.text, d.title, d.uri, p.place, d.said_at, b.name as board, best.score::float8 as score
            from best join graphboard.passage p on p.id = best.id join graphboard.document d on d.id = p.document join graphboard.board b on b.id = p.board
           order by best.score desc, p.id
          """,
          [query, Enum.map(named, & &1["id"]), boards, opts[:limit], alike, opts[:per_document]] ++
            Enum.map(~w(k1 b rrf_k depth common words names alike), &ranking[&1])
        )

      %{"named" => named, "passages" => passages}
    end)
  end

  @doc false
  # Inside `DB.as/2`: the ids of the `near` passages nearest to a question's vector, by the model that made that
  def alike(vector, boards, near, few \\ 20_000),
    do: :passage |> Embedding.near(vector, Embedder.model(), near, boards: boards, few: few) |> Enum.map(& &1["id"])

  @doc """
  What is linked to the things `ids`, up to `:hops` (1, at most 4) links away and `:limit` (200) things, nearest first, and of those equally near the ones that a link of more `spread` leads to, then the newest:
  `%{"nodes" => [%{..., "distance", "links"}], "edges" => [...]}`; `"links"` is how many a thing has in all. With `hops: 0`, the things alone. What is retired is not led to, but tells its `"status"` to whoever asks for it by its id. `spread` on a link is how much of a thing's activation it passes on.

  `:links` (kinds of links) or `:vocabularies` (all links of those) are the only ones followed, up to 20 links away; without `:hops`
  they are followed to the end if each of them is transitive (a to b to c is a to c). `:way` is `"out"` (from source to target), `"in"` or `"both"`. So what stops when `x` stops is `links: ["depends_on"], way: "in"`.
  """
  def neighbours(principal, ids, opts \\ []) do
    DB.as(principal, fn ->
      with {:ok, links} <- links(opts[:links], opts[:vocabularies]),
           {:ok, way} <- way(opts[:way]) do
        # along links that carry on (a depends on b, b on c) the answer is at the end
        hops = opts[:hops] || if(links != nil and Enum.all?(links, & &1["transitive"]), do: @far, else: 1)
        most = if links, do: @far, else: 4

        around(
          ids,
          min(hops, most),
          min(opts[:limit] || 200, 5_000),
          links && Enum.map(links, & &1["name"]),
          way,
          opts[:valid]
        )
      end
    end)
  end

  defp links(nil, nil), do: {:ok, nil}

  defp links(names, vocabularies) do
    rows = DB.all("select name, vocabulary, transitive from graphboard.term where kind = 'link'")
    unknown = List.wrap(names) -- Enum.map(rows, & &1["name"])
    asked = Enum.filter(rows, &(&1["name"] in List.wrap(names) or &1["vocabulary"] in List.wrap(vocabularies)))

    cond do
      unknown != [] -> {:error, "there is no kind of link called #{Enum.join(unknown, ", ")}"}
      asked == [] -> {:error, "there are no links in #{Enum.join(List.wrap(vocabularies), ", ")}"}
      true -> {:ok, asked}
    end
  end

  defp so(at) do
    at = "coalesce(#{at}::text::timestamptz, clock_timestamp())"
    "(valid_from is null or valid_from <= #{at}) and (valid_to is null or valid_to > #{at})"
  end

  defp way(way) when way in [nil, "both", "out", "in"], do: {:ok, way || "both"}
  defp way(_), do: {:error, "way is out, in or both"}

  @doc false
  # only links that are so at the moment `valid`, which is now if nothing else is asked
  def around(ids, hops, limit, only \\ nil, way \\ "both", valid \\ nil) do
    start = for id <- ids |> Enum.uniq() |> Enum.take(@starts), uuid?(id), into: %{}, do: {String.downcase(id), 0}

    distance =
      Enum.reduce_while(1..hops//1, {start, Map.keys(start)}, fn hop, {seen, edge} ->
        next =
          """
          select x.id from (select target as id, relation from graphboard.edge where $4 <> 'in' and source = any($1::text[]::uuid[]) and status <> 'retired' and #{so("$5")}
                            union all select source, relation from graphboard.edge where $4 <> 'out' and target = any($1::text[]::uuid[]) and status <> 'retired' and #{so("$5")}) x
            join graphboard.node n on n.id = x.id and n.status <> 'retired' join graphboard.term t on t.name = x.relation
           where $3::text[] is null or x.relation = any($3)
           group by x.id order by max(t.spread) desc, max(n.updated_at) desc, x.id limit $2
          """
          |> DB.all([edge, limit + map_size(seen), only, way, valid])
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
        """
        select id, type, key, name, props, status, origin, board, updated_at,
               (select count(*) from graphboard.edge e where e.source = n.id and e.status <> 'retired' and #{so("$2")})
               + (select count(*) from graphboard.edge e where e.target = n.id and e.status <> 'retired' and #{so("$2")}) as links
          from graphboard.node n where id = any($1::text[]::uuid[])
        """,
        [all, valid]
      )

    edges =
      DB.all(
        "select e.id, e.source, e.target, e.relation, e.status, e.origin, e.board, e.valid_from, e.valid_to, t.spread from graphboard.edge e join graphboard.term t on t.name = e.relation where e.source = any($1::text[]::uuid[]) and e.target = any($1::text[]::uuid[]) and e.status <> 'retired' and ($2::text[] is null or e.relation = any($2)) and #{so("$3")}",
        [all, only, valid]
      )

    %{
      "nodes" =>
        nodes |> Enum.map(&Map.put(&1, "distance", distance[&1["id"]])) |> Enum.sort_by(&{&1["distance"], &1["name"]}),
      "edges" => edges
    }
  end

  @doc """
  A question to the graph, answered as text for a model's context. `"about"` takes `"ids"` (or `"text"`, whose names it looks up, the
  first five) and tells of each what it is, what it is linked to, the newest first, and what was said of it, each with where that is from:
  first what a source wrote about the thing itself, then the newest that names it. `"boards"` (names) keeps to what is on those, and `"visibility"` to boards that are for these. `"max"`
  (4,000) caps the characters: each thing gets an equal part, and what one leaves goes to the next; whole lines are left out, from the end.
  After a `Discrepancy` comes the thing that it is about. With `"actions" => true` each is told with what may be done about it by the one who
  asks (`Graphboard.Action`), what was proposed and waits for a yes, and what was refused.
  """
  def view(principal, name, params)

  def view(principal, "about", params) do
    DB.as(principal, fn ->
      boards =
        if names = Access.among(params["boards"], params["visibility"]),
          do: for(b <- DB.all("select id from graphboard.board where name = any($1)", [names]), do: b["id"])

      here? = &(boards == nil or &1["board"] in boards)

      ids =
        (params["ids"] && params["ids"] |> Enum.uniq() |> Enum.take(@viewed)) ||
          params["text"] |> to_string() |> Names.in_text() |> Enum.filter(here?) |> Enum.map(& &1["id"]) |> Enum.take(5)

      ids = with_subjects(ids)
      %{"nodes" => nodes, "edges" => edges} = around(ids, 1, 200)
      by_id = for n <- nodes, here?.(n), n["status"] != "retired", into: %{}, do: {n["id"], n}
      edges = Enum.filter(edges, &(here?.(&1) and by_id[&1["source"]] != nil and by_id[&1["target"]] != nil))
      asked = ids |> Enum.map(&by_id[String.downcase(&1)]) |> Enum.reject(&is_nil/1)

      {blocks, _} =
        asked
        |> Enum.with_index()
        |> Enum.map_reduce(params["max"] || 4_000, fn {n, i}, left ->
          block =
            n |> about(edges, by_id, boards, may(n, asked, params["actions"])) |> fit(div(left, length(asked) - i) - 2)

          {block, left - String.length(block) - 2}
        end)

      %{"text" => blocks |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n"), "ids" => Enum.map(asked, & &1["id"])}
    end)
  end

  def view(_principal, name, _params), do: {:error, "there is no view #{name}"}

  # what is not as expected says little without the thing itself, which comes right after it
  defp with_subjects(ids) do
    about =
      """
      select e.source, e.target from graphboard.edge e join graphboard.node n on n.id = e.source
       where e.source = any($1::text[]::uuid[]) and e.relation = 'about' and e.status <> 'retired' and n.type in ('Discrepancy', 'Question') and e.board = n.board
      """
      |> DB.all([Enum.filter(ids, &uuid?/1)])
      |> Map.new(&{&1["source"], &1["target"]})

    ids |> Enum.flat_map(&[&1 | List.wrap(about[String.downcase(to_string(&1))])]) |> Enum.uniq() |> Enum.take(@viewed)
  end

  # the first line says what it is, so without it there is nothing
  defp fit([first | rest], room) do
    if String.length(first) > room do
      ""
    else
      {lines, _} =
        Enum.reduce(rest, {[first], room - String.length(first)}, fn line, {lines, left} ->
          size = String.length(line) + 1
          if size <= left, do: {[line | lines], left - size}, else: {lines, left}
        end)

      lines |> Enum.reverse() |> Enum.join("\n")
    end
  end

  # of what is told beside it, that is said there
  defp may(n, asked, true) do
    others = for %{"id" => id} <- asked, id != n["id"], do: id

    # what waits or was refused too, so that it is not proposed again in other words
    for(a <- Action.asked_of(n["id"]), do: "- #{a |> Action.asked_in_words() |> line() |> shorten(300)}") ++
      for a <- Action.may_be_done(n["id"]),
          a["thing"] not in others,
          do: "- may be done, with `act`: #{a |> Action.in_words() |> line()}"
  end

  defp may(_, _, _), do: []

  defp about(n, edges, by_id, boards, may) do
    links =
      edges
      |> Enum.filter(&(n["id"] in [&1["source"], &1["target"]] and &1["source"] != &1["target"]))
      |> Enum.group_by(&{&1["relation"], &1["source"] == n["id"]})
      # what is said in few words first
      |> Enum.sort_by(fn {_, es} -> length(es) end)
      |> Enum.map(fn {{relation, out?}, es} ->
        near =
          es
          |> Enum.map(&by_id[if(out?, do: &1["target"], else: &1["source"])])
          # two boards may say the same
          |> Enum.uniq()
          |> Enum.sort_by(&(&1["props"]["date"] || ""), :desc)

        more = length(near) - 6
        words = String.replace(relation, "_", " ")

        "- #{words}#{if out?, do: "", else: " this"}: #{near |> Enum.take(6) |> Enum.map_join("; ", &label/1)}#{if more > 0, do: "; and #{more} more"}"
      end)

    # what is in a row, from the row itself: its table's text has it among others
    cells =
      with %{} = cells when cells != %{} <- n["props"]["cells"] do
        kept = for {k, v} <- Enum.sort(cells), is_binary(v) or is_number(v) or is_boolean(v), do: "#{k}: #{v}"
        ["- #{kept |> Enum.take(40) |> Enum.map_join("; ", &(&1 |> line() |> shorten(200)))} (#{line(n["key"])})"]
      else
        _ -> []
      end

    said =
      DB.all(
        """
        select p.text, d.uri, p.place, d.said_at, d.about, #{rows()} as rows from graphboard.passage p join graphboard.document d on d.id = p.document
          left join graphboard.node t on t.id = d.about
         where (d.about = $1::text::uuid or p.id in (select passage from graphboard.mention where node = $1::text::uuid))
           and ($2::text[] is null or p.board = any($2::text[]::uuid[]))
         order by d.about is not distinct from $1::text::uuid desc, case when d.about = $1::text::uuid then p.n end, d.said_at desc nulls last, p.n limit 3
        """,
        [n["id"], boards]
      )
      # what the first line has is not said twice
      |> Enum.reject(
        &(&1["text"] == n["props"]["title"] or (cells != [] and String.starts_with?(n["key"], &1["uri"] <> "!")))
      )
      |> own_lines(n["id"])
      |> Enum.map(fn p ->
        text = p["text"] |> String.replace("**", "") |> line() |> shorten(600)
        "> #{text} (#{from(p)})"
      end)

    title = if t = title(n), do: ": " <> line(t), else: ""

    called =
      case for(l when is_binary(l) <- List.wrap(n["props"]["labels"]), do: line(l)) do
        [] -> []
        labels -> ["- also called: #{labels |> Enum.take(8) |> Enum.join("; ") |> shorten(300)}"]
      end

    facts =
      case for(
             {k, v} <- Enum.sort(n["props"]),
             k not in @shown,
             is_binary(v) or is_number(v) or is_boolean(v),
             do: "#{k}: #{v}"
           ) do
        [] -> []
        facts -> ["- #{facts |> Enum.take(12) |> Enum.map_join("; ", &(&1 |> line() |> shorten(200)))}"]
      end

    # what is said of it that does not agree
    told = if boards == nil or n["board"] in boards, do: Graphboard.Belief.lines(n["board"], n["id"]), else: []

    # what was last seen of it
    now =
      for o <-
            DB.all(
              "select distinct on (property) property, value, at from graphboard.observation where node = $1::text::uuid and ($2::text[] is null or board = any($2::text[]::uuid[])) order by property, at desc, id desc limit 12",
              [n["id"], boards]
            ),
          do:
            "- now #{line(o["property"])}: #{line(o["value"])}, since #{Calendar.strftime(o["at"], "%Y-%m-%d %H:%M")} UTC"

    [
      "**#{line(n["name"])}** (#{n["type"]})#{title}"
      | may ++ called ++ cells ++ facts ++ now ++ told ++ Enum.take(said, 1) ++ links ++ Enum.drop(said, 1)
    ]
  end

  defp shorten(text, most), do: if(String.length(text) > most, do: String.slice(text, 0, most) <> "…", else: text)

  defp label(n), do: line(n["name"]) <> if(t = title(n), do: " (#{t |> line() |> shorten(90)})", else: "")

  @doc "A text as one line. Whoever may write to one board chooses its words; a view is read line by line, so none of them may begin a line of its own."
  def line(text), do: String.replace(text, ~r/[\s\p{Cc}\p{Z}\x{202A}-\x{202E}\x{2066}-\x{2069}]+/u, " ")

  @doc "Where a passage is from, on one line: its document, its place there, and the day."
  def from(p) do
    date = p["said_at"] && Calendar.strftime(p["said_at"], "%Y-%m-%d")
    [p["uri"], p["place"], date] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.map_join(", ", &line/1)
  end

  @doc "The title among a thing's properties, if it is a text: whoever writes there may put anything."
  def title(%{"props" => %{"title" => title}}) when is_binary(title), do: title
  def title(_), do: nil

  @doc "A graph query in pgGraph's part of GQL, over an index that follows the tables by some seconds (`Graphboard.Index`). Start from an `id`: a name is looked for in every thing."
  def gql(principal, query, params \\ %{}) do
    DB.as(principal, fn ->
      "select row from graph.gql($1, params => $2) limit 1000" |> DB.all([query, params]) |> Enum.map(& &1["row"])
    end)
  end

  @doc "All of the boards named, for a page to draw: the things that are most linked, up to `:limit` (3,000), and the links between them."
  def picture(principal, opts \\ []) do
    DB.as(principal, fn ->
      boards = Access.among(opts[:boards], opts[:visibility])

      nodes =
        DB.all(
          """
          select n.id, n.type, n.key, n.name, n.status, n.origin, n.props->>'title' as title, b.name as board, coalesce(e.c, 0) as links
            from graphboard.node n join graphboard.board b on b.id = n.board
            left join (select id, count(*) as c from (select source as id from graphboard.edge union all select target from graphboard.edge) x group by id) e on e.id = n.id
           where n.status <> 'retired' and ($1::text[] is null or b.name = any($1)) order by links desc, n.id limit $2
          """,
          [boards, min(opts[:limit] || 3_000, 100_000)]
        )

      ids = Enum.map(nodes, & &1["id"])

      %{
        "nodes" => nodes,
        "edges" =>
          DB.all(
            "select id, source, target, relation, status, origin from graphboard.edge where source = any($1::text[]::uuid[]) and target = any($1::text[]::uuid[]) and status <> 'retired'",
            [ids]
          )
      }
    end)
  end

  @doc """
  A board (its name) as `add/3` takes it: `{:ok, %{"nodes" => [...], "edges" => [...]}}`, each also with its `"id"`. The things that were changed
  last come first, up to `:limit` (10,000, at most 100,000), of the kinds `:kinds` if those are given; then the links of the board between them, or from one of them to a thing
  on another board, which is told by its id. Not its documents, nor what is retired or no longer so.
  """
  def whole(principal, name, opts \\ []) do
    DB.as(principal, fn ->
      case DB.one("select id from graphboard.board where name = $1", [name]) do
        nil -> {:error, :not_found}
        %{"id" => board} -> {:ok, things_and_links(board, opts[:kinds], min(opts[:limit] || 10_000, 100_000))}
      end
    end)
    |> case do
      {:ok, {_, _} = answer} -> answer
      answer -> answer
    end
  end

  defp things_and_links(board, kinds, limit) do
    nodes =
      DB.all(
        """
        select id, type, key, name, props, status from graphboard.node
         where board = $1::text::uuid and status <> 'retired' and ($2::text[] is null or type = any($2)) order by updated_at desc, id limit $3
        """,
        [board, kinds, limit]
      )

    # an end that is on this board and not among those told is left out with its link
    edges =
      DB.all(
        """
        select e.id, e.relation, e.props, e.status, e.valid_from, e.valid_to,
               case when a.board = e.board then jsonb_build_array(a.type, a.key) else to_jsonb(a.id) end as source,
               case when b.board = e.board then jsonb_build_array(b.type, b.key) else to_jsonb(b.id) end as target
          from graphboard.edge e join graphboard.node a on a.id = e.source join graphboard.node b on b.id = e.target
         where e.board = $1::text::uuid and e.status <> 'retired' and (e.valid_to is null or e.valid_to > now())
           and (e.source = any($2::text[]::uuid[]) or e.target = any($2::text[]::uuid[]))
           and (a.board <> e.board or e.source = any($2::text[]::uuid[])) and (b.board <> e.board or e.target = any($2::text[]::uuid[]))
         order by e.created_at, e.id
        """,
        [board, Enum.map(nodes, & &1["id"])]
      )

    %{"nodes" => nodes, "edges" => edges}
  end

  @doc "The kinds that the things on the boards named are of, in order of name."
  def kinds(principal, boards) do
    DB.as(principal, fn ->
      """
      select distinct n.type from graphboard.node n join graphboard.board b on b.id = n.board
       where n.status <> 'retired' and b.name = any($1) order by n.type
      """
      |> DB.all([boards])
      |> Enum.map(& &1["type"])
    end)
  end

  @doc "The kinds of the links on the boards named, in order of name."
  def link_kinds(principal, boards) do
    DB.as(principal, fn ->
      """
      select distinct e.relation from graphboard.edge e join graphboard.board b on b.id = e.board
       where e.status <> 'retired' and b.name = any($1) order by e.relation
      """
      |> DB.all([boards])
      |> Enum.map(& &1["relation"])
    end)
  end

  @doc """
  What writes to the boards that `principal` may read, each row with its `board` (an id): `"principals"`, who made how many
  changes and when last, and `"origins"`, how many things and links there are of each and when one was last written.
  """
  def writers(principal) do
    DB.as(principal, fn ->
      %{
        "principals" =>
          DB.all("""
          select c.board, p.name, p.kind, c.n as changes, c.at
            from (select board, by, count(*) as n, max(at) as at from graphboard.change group by board, by) c
            left join graphboard.principal p on p.id = c.by order by c.at desc, p.name
          """),
        "origins" =>
          DB.all("""
          select board, origin, sum(things)::bigint as things, sum(links)::bigint as links, max(at) as at
            from (select board, origin, count(*) as things, 0::bigint as links, max(updated_at) as at from graphboard.node group by board, origin
                  union all
                  select board, origin, 0, count(*), max(created_at) from graphboard.edge group by board, origin) x
           group by board, origin order by max(at) desc, origin
          """)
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

  @doc "Which things each of `words` means, as `%{word => [id]}`: an id, a type and a key (`Decision/S-340`), or else what it names (`Graphboard.Names`)."
  def find(principal, words) do
    DB.as(principal, fn ->
      pairs = for w <- words, [type, key] <- [String.split(w, "/", parts: 2)], do: %{"t" => type, "k" => key, "w" => w}

      exact =
        DB.all(
          """
          select id::text as word, id from graphboard.node where id = any($1::text[]::uuid[])
          union all select x.w, n.id from jsonb_to_recordset($2) as x(t text, k text, w text) join graphboard.node n on n.type = x.t and n.key = x.k
          """,
          [Enum.filter(words, &uuid?/1), pairs]
        )
        |> Enum.group_by(& &1["word"], & &1["id"])

      for w <- words,
          into: %{},
          do: {w, exact[w] || exact[String.downcase(w)] || Enum.map(Names.in_text(w), & &1["id"])}
    end)
  end

  @doc "The passages that name a thing, the newest first."
  def said(principal, id, limit \\ 5) do
    DB.as(principal, fn ->
      """
      select p.text, d.uri, p.place, d.title, d.said_at, d.about, #{rows()} as rows from graphboard.mention m join graphboard.passage p on p.id = m.passage
        join graphboard.document d on d.id = p.document left join graphboard.node t on t.id = d.about where m.node = $1::text::uuid order by d.said_at desc nulls last, p.n limit $2
      """
      |> DB.all([id, limit])
      |> own_lines(id)
      |> Enum.map(&Map.drop(&1, ["about", "rows"]))
    end)
  end

  # Rows stand together in the text of a table, each on a line, and what is beside this one is of somebody else: of such a passage only the lines that name it
  defp own_lines(passages, id) do
    if Enum.any?(passages, & &1["rows"]) do
      # `shared`: a row of another table has this number too, and which of the two is meant there nobody can say
      words =
        DB.all(
          """
          select l.text, n.key, n.type = 'Row' and exists (select from graphboard.label o join graphboard.node r on r.id = o.node
                   where o.text = l.text and o.board = l.board and o.node <> l.node and r.type = 'Row') as shared
            from graphboard.label l join graphboard.node n on n.id = l.node where l.node = $1::text::uuid
          """,
          [id]
        )

      own = fn uri -> for w <- words, not w["shared"] or String.starts_with?(w["key"], uri <> "!"), do: w["text"] end

      for p <- passages,
          text = if(p["rows"] && p["about"] != id, do: lines_with(p["text"], own.(p["uri"])), else: p["text"]),
          text != "",
          do: %{p | "text" => text}
    else
      passages
    end
  end

  # whether a passage is of a table: also when the table itself was forgotten, and its rows are still there
  defp rows do
    """
    (coalesce(t.type = 'Table', false) or exists (select from graphboard.mention x join graphboard.node r on r.id = x.node
      where x.passage = p.id and r.type = 'Row' and starts_with(r.key, d.uri || '!')))
    """
  end

  defp lines_with(text, words),
    do: text |> String.split("\n") |> Enum.filter(&Names.has?(&1, words)) |> Enum.join("\n")

  @doc """
  The kinds of things and links there are; `"ends"` is what a link may join, as pairs, where `nil` is anything. `"taken"` says that a
  kind is of a published ontology (`Graphboard.Ontology`), of which there may be hundreds.
  """
  def terms(principal),
    do:
      DB.as(principal, fn ->
        DB.all("""
        select name, vocabulary, kind, parent, spread::float8 as spread, transitive, iri, match, about,
               exists (select from graphboard.vocabulary v where v.name = t.vocabulary and v.taken_at is not null) as taken,
               (select coalesce(jsonb_agg(jsonb_build_array(e.source, e.target) order by e.source, e.target), '[]') from graphboard.term_ends e where e.relation = t.name) as ends
          from graphboard.term t order by kind, name
        """)
      end)

  @doc false
  def uuid?(id), do: is_binary(id) and id =~ ~r/\A[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z/
end

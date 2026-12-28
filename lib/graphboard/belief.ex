defmodule Graphboard.Belief do
  @moduledoc """
  Who says what, how far each is trusted, and what is believed when they do not agree. No model. `priv/sql/021_belief.sql` has the tables and works it out.

  - A **statement** is of a thing and one property of it, by a source: a person or a paper that is in the graph, or else whoever tells it. What was said
    stays, also when it is taken back.
  - **Trust** in a source is a number between 0 and 1: what a board begins with, moved by how often what it said was right. Right is what somebody
    answered, never what is believed, which would only prove itself.
  - **What is believed** follows from these, in one of three ways that a board chooses (`resolve`): the `newest`, the most `trusted`, or all of it `weighed`
    together. It becomes an observation (`Graphboard.World`), so whatever goes by what is so now goes by this.
  - When two answers are too close (`margin`), nothing changes, and there is a **`Question`** in the graph, `about` the thing, with the answers that there are.
    The action `answer it` ends it, or what is said later does.

  How it settles is worked out when something is said, answered or set, not as time goes by.
  """
  alias Graphboard.{DB, Graph, World}

  # settling anew all of a board
  @anew 120_000
  @ways ~w(resolve margin trust weight half_life)

  @doc """
  What was said, on a board (its id): a list of `%{"thing" => id or [type, key], "property" => "Amount", "value" => "900"}`, with who says it (`"source"`,
  a thing as well; else it is `by`), where that is from (`"evidence"`), how sure they are (`"sure"`, up to 1) and when they said it (`"at"`). When it was so is
  `"valid_from"` and `"valid_to"`, each if known: without them it is so from when it was said. With `"taken_back" => true` and no
  value, what this source said of it counts no more. Answers with what each is believed to be now (the `value`, how far, `p`), and whether that is `settled`.
  """
  def state(by, board, said) do
    told = DB.as(by, fn -> stated(board, said) end)
    with {:ok, _} <- told, do: Graphboard.Expectation.Runner.observed()
    told
  end

  @doc false
  # as `state/3`, inside `DB.as/2`
  def stated(board, said) do
    ends = Enum.flat_map(said, &[&1["thing"], &1["source"]]) |> Enum.reject(&is_nil/1)
    known = Graph.ids(board, ends)

    cond do
      (missing = Enum.uniq(for e <- ends, known[e] == nil, do: e)) != [] ->
        {:error, "not there: #{Enum.map_join(missing, ", ", &(&1 |> List.wrap() |> Enum.join("/")))}"}

      not Enum.all?(said, &said?/1) ->
        {:error, "each statement has a thing, a property and a value, as text, and `sure` above 0 and up to 1"}

      true ->
        lock(board)
        {back, new} = Enum.split_with(said, &(&1["taken_back"] == true))
        for s <- back, do: take_back(board, known[s["thing"]], known[s["source"]], s["property"])
        keep(board, known, new)
        settle(board, said |> Enum.map(&{known[&1["thing"]], &1["property"]}) |> Enum.uniq())
    end
  end

  defp said?(s) do
    s["thing"] != nil and is_binary(s["property"]) and (is_binary(s["value"]) or s["taken_back"] == true) and
      (s["sure"] == nil or (is_number(s["sure"]) and s["sure"] > 0 and s["sure"] <= 1))
  end

  # the same as in `Graphboard.World`: one after another
  defp lock(board), do: DB.all("select pg_advisory_xact_lock(hashtextextended('world ' || $1, 0))::text", [board])

  defp take_back(board, node, source, property) do
    DB.all(
      """
      update graphboard.statement set ended_at = clock_timestamp() where board = $1::text::uuid and node = $2::text::uuid and property = $3
         and said_by = coalesce($4::text::uuid, graphboard.me()) and ended_at is null
      """,
      [board, node, property, source]
    )
  end

  defp keep(_, _, []), do: :ok

  defp keep(board, known, said) do
    rows =
      for {s, n} <- Enum.with_index(said) do
        s
        |> Map.take(~w(property value evidence sure at valid_from valid_to))
        |> Map.merge(%{"n" => n, "node" => known[s["thing"]], "source" => known[s["source"]]})
      end

    DB.all(
      """
      insert into graphboard.statement (board, node, property, value, source, evidence, sure, at, valid_from, valid_to)
      select $1::text::uuid, x.node, x.property, x.value, x.source, x.evidence, coalesce(x.sure, 1), coalesce(x.at, clock_timestamp()), x.valid_from, x.valid_to
        from jsonb_to_recordset($2) as x(n int, node uuid, property text, value text, source uuid, evidence text, sure real, at timestamptz, valid_from timestamptz, valid_to timestamptz)
       -- said again of the same moment is the same
       where not exists (select from graphboard.statement s where s.node = x.node and s.board = $1::text::uuid and s.property = x.property and s.value = x.value
                            and s.said_by = coalesce(x.source, graphboard.me()) and s.at = x.at and s.ended_at is null
                            and (s.valid_from, s.valid_to) is not distinct from (x.valid_from, x.valid_to))
       order by x.n
      """,
      [board, rows]
    )
  end

  @doc false
  def heard?(board, node, property) do
    sql =
      "select exists (select from graphboard.statement where node = $1::text::uuid and board = $2::text::uuid and property = $3 and ended_at is null) as yes"

    DB.one(sql, [node, board, property])["yes"]
  end

  # What is believed becomes what is so, or a question. All are worked out at once, and only what is another now is written
  defp settle(board, pairs) do
    found =
      DB.all(
        """
        select x.node, x.property, b.value, b.p, b.at, b.disputed, o.value as had, o.at as had_at, q.key as question, q.name, q.props->>'state' as state, q.props->>'title' as title, q.props->>'settled_as' as settled_as
          from jsonb_to_recordset($2) as x(node uuid, property text) cross join lateral
               (select * from graphboard.believed(x.node, $1::text::uuid, x.property) b where b.wins) b
          left join lateral (select v.value, v.at from graphboard.observation v where v.node = x.node and v.board = $1::text::uuid and v.property = x.property
                              order by v.at desc, v.id desc limit 1) o on true
          left join lateral (select n.key, n.name, n.props from graphboard.edge e join graphboard.node n on n.id = e.source
                              where e.target = x.node and e.board = $1::text::uuid and e.relation = 'about' and n.type = 'Question' and n.origin = 'belief'
                                and n.props->>'property' = x.property limit 1) q on true
        """,
        [board, for({node, property} <- pairs, do: %{"node" => node, "property" => property})]
      )

    {disputed, clear} = Enum.split_with(found, & &1["disputed"])

    # a question that is open with the same answers is there already
    asked =
      for {r, answers} <- answers(board, disputed), {r["state"], r["title"]} != {"open", words(answers)} do
        {r["node"], r["property"], answers}
      end

    ask(board, asked)

    # an older word that counts for more is so from now on, not from then
    since = fn r ->
      if r["had_at"] == nil or DateTime.compare(r["at"], r["had_at"]) == :gt, do: DateTime.to_iso8601(r["at"])
    end

    new =
      for r <- clear, r["had"] != r["value"] do
        %{"thing" => r["node"], "property" => r["property"], "value" => r["value"], "at" => since.(r)}
      end

    if new != [], do: World.kept(board, new)

    closed(
      board,
      for(
        r <- clear,
        r["state"] == "open" or (r["state"] == "settled" and r["settled_as"] != r["value"]),
        do: {r["question"], r["name"], "settled", r["value"]}
      )
    )

    for r <- found do
      r
      |> Map.take(["property", "value"])
      |> Map.merge(%{"thing" => r["node"], "settled" => not r["disputed"], "p" => Float.round(r["p"], 3)})
    end
  end

  defp believed(board, node, property, known \\ nil, valid \\ nil) do
    board |> answers([%{"node" => node, "property" => property}], known, valid) |> hd() |> elem(1)
  end

  # all in one query, since Postgres plans the function anew for each
  defp answers(board, asked, known \\ nil, valid \\ nil) do
    rows =
      DB.all(
        """
        select x.n, b.value, b.p, b.at, b.wins, b.disputed,
               (select jsonb_agg(jsonb_build_object('name', coalesce(n.name, p.name, 'somebody'), 'id', s.said_by, 'at', s.at, 'sure', s.sure, 'evidence', s.evidence, 'valid_from', s.valid_from, 'valid_to', s.valid_to) order by i.n)
                  from unnest(b.statements) with ordinality i(id, n) join graphboard.statement s on s.id = i.id
                  left join graphboard.node n on n.id = s.source left join graphboard.principal p on p.id = s.by) as by
          from jsonb_to_recordset($2) as x(n int, node uuid, property text) cross join lateral
               graphboard.believed(x.node, $1::text::uuid, x.property, $3::text::timestamptz, $4::text::timestamptz) with ordinality
                 b(value, p, best, statements, at, wins, disputed, place)
         order by x.n, b.place
        """,
        [
          board,
          for({r, n} <- Enum.with_index(asked), do: %{"n" => n, "node" => r["node"], "property" => r["property"]}),
          known,
          valid
        ]
      )
      |> Enum.group_by(& &1["n"], &Map.delete(&1, "n"))

    for {r, n} <- Enum.with_index(asked), do: {r, rows[n] || []}
  end

  defp shown(answers) do
    for a <- answers, do: a |> Map.take(["value", "at", "wins", "by"]) |> Map.put("p", Float.round(a["p"], 3))
  end

  @doc """
  What is believed of one property of a thing (its id or `[type, key]`), the best first: each `value` with `p`, how far it is believed, and `by` whom. With `"known"`: as
  it was known at that moment; with `"valid"`: of what was so then. With `"history": true` there is also the `history`: all that was said and not taken back, with
  when it was so, the earliest first.
  """
  def of(by, board, thing, property, asked \\ %{}) do
    DB.as(by, fn ->
      case thing(Graph.ids(board, [thing])[thing]) do
        nil ->
          {:error, :not_found}

        %{"id" => node} ->
          answers = believed(board, node, property, asked["known"], asked["valid"])
          found = %{"settled" => answers != [] and not hd(answers)["disputed"], "answers" => shown(answers)}
          if asked["history"] == true, do: Map.put(found, "history", history(board, node, property)), else: found
      end
    end)
  end

  defp history(board, node, property) do
    DB.all(
      """
      select s.value, coalesce(n.name, p.name, 'somebody') as by, s.at, s.evidence, s.valid_from, s.valid_to from graphboard.statement s
        left join graphboard.node n on n.id = s.source left join graphboard.principal p on p.id = s.by
       where s.board = $1::text::uuid and s.node = $2::text::uuid and s.property = $3 and s.ended_at is null
       order by graphboard.starts(s), s.at, s.id limit 200
      """,
      [board, node, property]
    )
  end

  @doc false
  # what was told of a time to come is settled once that has come. Answers with the moment to go on from
  def turned(since) do
    %{"now" => now} = hd(DB.system("select clock_timestamp() as now"))

    for %{"board" => board, "by" => by, "things" => things} <-
          DB.system("select board, by, things from graphboard.belief_turned($1)", [since]) do
      DB.as(by, fn ->
        lock(board)
        settle(board, for(t <- things, do: {t["node"], t["property"]}))
      end)
    end

    now
  end

  @doc false
  # inside `DB.as/2`: of which properties of this thing (its `id` and `board`) sources say different things. Each has its `answers` as `of/5` gives
  # them, with the `trust` in whoever says it, whether it is `settled`, and the `question` (its id) when one is open; `how` the board settles them.
  def of_thing(%{"id" => node, "board" => board}) do
    properties =
      DB.all(
        "select property from graphboard.statement where node = $1::text::uuid and board = $2::text::uuid and ended_at is null group by 1 having count(distinct lower(btrim(value))) > 1 order by 1 limit 20",
        [node, board]
      )

    if properties == [] do
      nil
    else
      trust = Map.new(known(board), &{&1["id"], &1["trust"]})

      said =
        for %{"property" => property} <- properties,
            [_, _ | _] = found <- [believed(board, node, property)] do
          answers =
            for a <- shown(found),
                do: Map.update!(a, "by", fn by -> Enum.map(by, &Map.put(&1, "trust", trust[&1["id"]])) end)

          question =
            DB.one(
              """
              select q.id from graphboard.edge e join graphboard.node q on q.id = e.source
               where e.target = $1::text::uuid and e.board = $2::text::uuid and e.relation = 'about' and e.status <> 'retired' and q.type = 'Question'
                 and q.props->>'property' = $3 and q.props->>'state' = 'open' limit 1
              """,
              [node, board, property]
            )

          %{
            "property" => property,
            "settled" => not hd(found)["disputed"],
            "question" => question["id"],
            "answers" => answers
          }
        end

      if said != [], do: %{"how" => now(board), "said" => said}
    end
  end

  @doc false
  # for `Graph.view/3`, inside `DB.as/2`: of what more than one answer is given
  def lines(board, node) do
    for %{"property" => property} <-
          DB.all(
            "select property from graphboard.statement where node = $1::text::uuid and board = $2::text::uuid and ended_at is null group by 1 having count(distinct value) > 1 order by 1 limit 6",
            [node, board]
          ),
        [_, _ | _] = answers <- [believed(board, node, property)] do
      "- #{Graph.line(property)} #{if hd(answers)["disputed"], do: "is not settled", else: "is said to be"}: #{words(answers)}"
    end
  end

  defp words(answers) do
    answers
    |> Enum.take(5)
    |> Enum.map_join("; ", fn a ->
      who = a["by"] |> Enum.take(3) |> Enum.map_join(", ", &Graph.line(&1["name"]))
      "#{Graph.line(a["value"])} (#{round(a["p"] * 100)} %, #{who})"
    end)
  end

  ## Questions

  defp key(%{"type" => type, "key" => key}, property) do
    key = "which #{property}: #{type} #{key}"
    if byte_size(key) <= 1_000, do: key, else: :sha256 |> :crypto.hash(key) |> Base.encode16(case: :lower)
  end

  defp thing(node), do: List.first(things([node]))

  defp things(nodes) do
    DB.all("select id, type, key, name from graphboard.node where id = any($1::text[]::uuid[])", [
      Enum.reject(nodes, &is_nil/1)
    ])
  end

  defp ask(_, []), do: :ok

  defp ask(board, asked) do
    things = asked |> Enum.map(&elem(&1, 0)) |> things() |> Map.new(&{&1["id"], &1})

    Graph.put(board, %{
      "origin" => "belief",
      "nodes" =>
        for {node, property, answers} <- asked do
          %{
            "type" => "Question",
            "key" => key(things[node], property),
            "name" => String.slice("What is #{property} of #{things[node]["name"]}?", 0, 200),
            "props" => %{"title" => words(answers), "property" => property, "state" => "open", "settled_as" => nil}
          }
        end,
      "edges" =>
        for {node, property, _} <- asked do
          %{"source" => ["Question", key(things[node], property)], "relation" => "about", "target" => node}
        end
    })
  end

  defp closed(_, []), do: :ok

  defp closed(board, questions) do
    Graph.put(board, %{
      "origin" => "belief",
      "nodes" =>
        for {key, name, state, answer} <- questions do
          %{"type" => "Question", "key" => key, "name" => name, "props" => %{"state" => state, "settled_as" => answer}}
        end
    })
  end

  @doc false
  # Somebody answered a question (its id), inside `DB.as/2`. Of what was said, each is right or not; and since that moves the trust in who said it, the
  # questions that are still open are looked at again.
  def answered(board, question, answer) do
    asked =
      DB.one(
        """
        select q.key, q.name, q.props->>'property' as property, (select e.target from graphboard.edge e where e.source = q.id and e.relation = 'about' and e.status <> 'retired' limit 1) as thing
          from graphboard.node q where q.id = $1::text::uuid and q.type = 'Question'
        """,
        [question]
      )

    if asked["property"] && asked["thing"] do
      DB.all(
        """
        insert into graphboard.verdict (statement, said_by, board, held)
        select s.id, s.said_by, s.board, lower(btrim(b.value)) = lower(btrim($4))
          from graphboard.believed($1::text::uuid, $2::text::uuid, $3) b join graphboard.statement s on s.id = any(b.statements)
        on conflict (statement) do update set held = excluded.held, by = graphboard.me(), at = clock_timestamp()
        """,
        [asked["thing"], board, asked["property"], answer]
      )

      World.kept(board, [
        %{"thing" => asked["thing"], "property" => asked["property"], "value" => answer, "acted" => true}
      ])
    end

    closed(board, [{asked["key"], asked["name"], "answered", answer}])

    settle(board, for(q <- open(board), do: {q["thing"], q["property"]}))
  end

  defp open(board) do
    DB.all(
      """
      select e.target as thing, q.props->>'property' as property from graphboard.node q join graphboard.edge e on e.source = q.id and e.relation = 'about' and e.status <> 'retired'
       where q.board = $1::text::uuid and q.type = 'Question' and q.props->>'state' = 'open' and q.props->>'property' is not null limit 500
      """,
      [board]
    )
  end

  ## What a board chooses

  @doc """
  How a board (its id) settles what does not agree; with some of these it is changed, which takes `manage`, and all that was said there is settled anew: `resolve` (`newest`, `trusted` or
  `weighed`), `margin` (ahead by less is not settled), `trust` (in whom nothing is known of), `weight` (as how many answers that trust counts) and `half_life` (in days; nil: what was said does not count for less as it gets older).
  """
  def rule(by, board, change \\ %{}) do
    change = Map.take(change, @ways)

    DB.as(
      by,
      fn ->
        with :ok <- if(change == %{}, do: :ok, else: manage(board)) do
          if change != %{} do
            now = Map.merge(now(board), change)

            DB.all(
              """
              insert into graphboard.belief_rule (board, resolve, margin, trust, weight, half_life) values ($1::text::uuid, $2, $3, $4, $5, $6)
              on conflict (board) do update set resolve = excluded.resolve, margin = excluded.margin, trust = excluded.trust, weight = excluded.weight, half_life = excluded.half_life
              """,
              [board | Enum.map(@ways, &real(now[&1]))]
            )

            anew(board)
          end

          now(board)
        end
      end,
      @anew
    )
  end

  defp real(n) when is_integer(n), do: n / 1
  defp real(other), do: other

  defp now(board) do
    DB.one(
      """
      select coalesce(r.resolve, 'newest') as resolve, coalesce(r.margin, 0.1)::float8 as margin, coalesce(r.trust, 0.8)::float8 as trust,
             coalesce(r.weight, 2)::float8 as weight, r.half_life::float8 as half_life
        from (select $1::text::uuid as board) b left join graphboard.belief_rule r using (board)
      """,
      [board]
    )
    |> Map.new(fn {k, v} -> {k, if(is_float(v), do: Float.round(v, 4), else: v)} end)
  end

  defp manage(board) do
    if DB.one("select 1 as yes from graphboard.may(3) m where m = $1::text::uuid", [board]),
      do: :ok,
      else: {:error, :forbidden}
  end

  @doc "The trust that a source begins with on a board (its id): a thing (its id or `[type, key]`) or the name of who has a key. It takes `manage`."
  def trust(by, board, who, trust) when is_number(trust) and trust > 0 and trust < 1 do
    DB.as(
      by,
      fn ->
        id =
          Graph.ids(board, [who])[who] ||
            (is_binary(who) && DB.one("select id from graphboard.principal where name = $1", [who])["id"])

        with :ok <- manage(board),
             true <- is_binary(id) || {:error, :not_found} do
          DB.all(
            "insert into graphboard.trust (board, who, trust) values ($1::text::uuid, $2::text::uuid, $3) on conflict (board, who) do update set trust = excluded.trust",
            [board, id, trust / 1]
          )

          lock(board)
          anew(board)
          Enum.find(known(board), &(&1["id"] == id)) || %{"id" => id, "trust" => trust}
        end
      end,
      @anew
    )
  end

  def trust(_, _, _, _), do: {:error, "`trust` is a number above 0 and below 1"}

  @doc "Whoever said something on a board (its id): how far each is `trust`ed now, and of how many answered questions (`of`) they were `right`."
  def sources(by, board), do: DB.as(by, fn -> known(board) end)

  defp known(board) do
    DB.all(
      """
      select s.said_by as id, coalesce(min(n.name), min(p.name)) as name, min(n.type) as type, round(graphboard.trusted($1::text::uuid, s.said_by)::numeric, 3)::float8 as trust,
             count(v.statement) filter (where v.held) as right, count(v.statement) as of, count(*) as statements
        from graphboard.statement s left join graphboard.node n on n.id = s.source left join graphboard.principal p on p.id = s.said_by
        left join graphboard.verdict v on v.statement = s.id
       where s.board = $1::text::uuid group by s.said_by order by 4 desc, 2
      """,
      [board]
    )
  end

  defp anew(board) do
    sql = "select distinct node, property from graphboard.statement where board = $1::text::uuid and ended_at is null"
    settle(board, for(s <- DB.all(sql, [board]), do: {s["node"], s["property"]}))
  end
end

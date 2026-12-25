defmodule Graphboard.World do
  @moduledoc """
  What is true now, what is expected to come of what is done, and what is learned when it comes out otherwise. The graph says what there is
  and how it hangs together; this says what happens in it. `priv/sql/015_world.sql` has the tables.

  - An **observation** is of a thing and one property of it: `works` of the gateway is `no`. What somebody did is one too, with `"acted"`.
  - A **rule** says what follows from a value, and over which links: when `running` becomes `no`, then `works` becomes `no`, for the thing
    itself and all that depends on it, within ten seconds.
  - A **prediction** is a rule used once, for one thing. It is made when the cause is observed, and settled by what is observed then.

  **How likely** (`p`) comes from how often it held: for these two things; when there is little of that, for others of the same concepts (`is_a`, or
  the same kind when a thing has no concept); when there is little of that too, for the rule as a whole.

  **What is learned.** `learn/2` finds what followed an act though nothing predicted it, and when it came again, adds the link that was missing, as
  `provisional`. It also tells which links promise what never comes; those it leaves for a person.

  When two things are done at almost the same time, what follows is counted for both.
  """
  alias Graphboard.{Belief, DB, Graph}

  # so many times it counts as if the wider group had been seen; and what a rule is worth before it was ever used
  @weight 2
  @first %{"confirmed" => 0.8, "provisional" => 0.5}

  @doc """
  What was seen or done, on a board (its id): a list of `%{"thing" => id or [type, key], "property" => "works", "value" => "no"}`, with `"at"`
  (now) and `"acted"` (false). Tell it each time something was looked at, also when it is as before: that is how it is known that what was
  expected did not come. Answers with the predictions this made, and how many earlier ones were settled.
  """
  def observe(by, board, seen) do
    told = DB.as(by, fn -> told(board, seen) end)

    # what should be so may be so no longer (`Graphboard.Expectation`)
    with {:ok, %{"changed" => n}} when n > 0 <- told, do: Graphboard.Expectation.Runner.observed()
    told
  end

  @doc false
  # as `observe/3`, inside `Graphboard.DB.as/2`
  def told(board, seen) do
    ids = Graph.ids(board, Enum.map(seen, & &1["thing"]))

    # where others have said what it is, to have looked is one more word on it; what is done is so (`Graphboard.Belief`)
    {said, seen} =
      Enum.split_with(seen, fn o ->
        o["acted"] != true and is_binary(o["value"]) and is_binary(o["property"]) and ids[o["thing"]] != nil and
          Belief.heard?(board, ids[o["thing"]], o["property"])
      end)

    with %{} = done <- kept(board, seen),
         stated when is_list(stated) <- if(said == [], do: [], else: Belief.stated(board, said)) do
      for %{"acted" => true, "property" => "answer", "value" => answer} = o <- seen, question?(ids[o["thing"]]) do
        Belief.answered(board, ids[o["thing"]], answer)
      end

      Map.update!(done, "changed", &(&1 + length(stated)))
    end
  end

  defp question?(id),
    do: DB.one("select type = 'Question' as yes from graphboard.node where id = $1::text::uuid", [id])["yes"]

  @doc false
  # what is so from now on, whoever says what
  def kept(board, seen) do
    known = Graph.ids(board, Enum.map(seen, & &1["thing"]))

    with [] <- for(%{"thing" => t} <- seen, known[t] == nil, do: t),
         nil <- Enum.find(seen, &(not (is_binary(&1["property"]) and is_binary(&1["value"])))) do
      # one after another, so that two tellers of the same thing do not both add it
      DB.all("select pg_advisory_xact_lock(hashtextextended('world ' || $1, 0))::text", [board])
      new = Enum.flat_map(seen, &keep(board, known[&1["thing"]], &1))
      settled = settle(board)
      made = Enum.flat_map(new, &predict(board, &1))
      %{"changed" => length(new), "predictions" => made, "settled" => settled + settle(board)}
    else
      [_ | _] = missing ->
        {:error, "not there: #{Enum.map_join(missing, ", ", &(&1 |> List.wrap() |> Enum.join("/")))}"}

      %{} ->
        {:error, "each observation has a thing, a property and a value, as text"}
    end
  end

  defp keep(board, node, o) do
    last =
      DB.one(
        "select id, value, seen_at from graphboard.observation where node = $1::text::uuid and property = $2 and board = $3::text::uuid order by at desc, id desc limit 1",
        [node, o["property"], board]
      )

    if last && last["value"] == o["value"] && o["acted"] != true do
      DB.all(
        "update graphboard.observation set seen_at = greatest(seen_at, coalesce($2::text::timestamptz, clock_timestamp())) where id = $1",
        [last["id"], o["at"]]
      )

      []
    else
      DB.all(
        """
        insert into graphboard.observation (board, node, property, value, at, seen_at, acted)
        select $1::text::uuid, $2::text::uuid, $3, $4, t, t, $6 from (select coalesce($5::text::timestamptz, clock_timestamp()) as t) x
        returning id, node, property, value, at
        """,
        [board, node, o["property"], o["value"], o["at"], o["acted"] == true]
      )
    end
  end

  # what is expected of an observation: not of what is so already, nor of what nobody ever looks at
  defp predict(board, o) do
    for r <- rules(board, o["property"], o["value"]), e <- expected(board, r, o["node"]), e["watched"], not e["so"] do
      DB.one(
        """
        insert into graphboard.prediction (board, cause, rule, source, target, distance, p, due)
        values ($1::text::uuid, $2, $3::text::uuid, $4::text::uuid, $5::text::uuid, $6, $7, $8::timestamptz + make_interval(secs => $9))
        on conflict do nothing returning id
        """,
        [board, o["id"], r["id"], o["node"], e["id"], e["distance"], e["p"], o["at"], r["within"]]
      )

      e
      |> Map.take(["id", "name", "type", "distance", "p"])
      |> Map.merge(%{"property" => r["effect_property"], "value" => r["effect_value"]})
    end
  end

  defp rules(board, property, value) do
    DB.all(
      "select id, name, links, way, effect_property, effect_value, within::float8 as within, status from graphboard.rule where board = $1::text::uuid and property = $2 and value = $3 and status <> 'retired'",
      [board, property, value]
    )
  end

  defp expected(board, rule, from) do
    %{"nodes" => near} =
      if rule["links"] == [],
        do: Graph.around([from], 0, 1),
        else: Graph.around([from], 20, 2_000, rule["links"], rule["way"])

    near = Enum.reject(near, &(&1["status"] == "retired"))
    now = now(board, Enum.map(near, & &1["id"]), rule["effect_property"])

    past =
      DB.all(
        "select source, target, count(*) as n, count(*) filter (where held) as held from graphboard.prediction where rule = $1::text::uuid and held is not null group by 1, 2",
        [rule["id"]]
      )

    kinds = kinds([from | Enum.map(near, & &1["id"])] ++ Enum.flat_map(past, &[&1["source"], &1["target"]]))

    for n <- near do
      self? = n["id"] == from
      alike = Enum.filter(past, &(&1["source"] == &1["target"] == self?))
      kin = Enum.filter(alike, &(kin?(kinds, &1["source"], from) and kin?(kinds, &1["target"], n["id"])))
      own = Enum.filter(alike, &(&1["source"] == from and &1["target"] == n["id"]))
      p = @first[rule["status"]] |> likely(alike) |> likely(kin) |> likely(own)

      n
      |> Map.take(["id", "name", "type", "key", "distance"])
      |> Map.merge(%{
        "p" => Float.round(p, 3),
        "seen" => own |> Enum.map(& &1["n"]) |> Enum.sum(),
        "watched" => is_map_key(now, n["id"]),
        "so" => now[n["id"]] == rule["effect_value"]
      })
    end
  end

  defp likely(before, past) do
    {n, held} = Enum.reduce(past, {0, 0}, fn r, {n, held} -> {n + r["n"], held + r["held"]} end)
    (held + @weight * before) / (n + @weight)
  end

  # by what they are examples of; by their kind when one of them is of nothing
  defp kinds(ids) do
    for r <-
          DB.all(
            "select id, type, graphboard.classes(id) as classes from graphboard.node where id = any($1::text[]::uuid[])",
            [Enum.uniq(ids)]
          ),
        into: %{},
        do: {r["id"], {r["type"], r["classes"]}}
  end

  defp kin?(kinds, a, b) do
    case {kinds[a], kinds[b]} do
      {nil, _} -> false
      {_, nil} -> false
      {{x, []}, {y, _}} -> x == y
      {{x, _}, {y, []}} -> x == y
      {{_, x}, {_, y}} -> x -- y != x
    end
  end

  defp now(board, ids, property) do
    for r <-
          DB.all(
            "select distinct on (node) node, value from graphboard.observation where board = $1::text::uuid and node = any($2::text[]::uuid[]) and property = $3 order by node, at desc, id desc",
            [board, ids, property]
          ),
        into: %{},
        do: {r["node"], r["value"]}
  end

  # It held if it was so at any moment between the cause and the end of the time; it did not if somebody looked after that and it had not been.
  # When the cause was undone before the time was over, nothing can be said, and it is not counted.
  defp settle(board) do
    DB.all(
      """
      delete from graphboard.prediction p using graphboard.observation c, graphboard.observation later
       where p.board = $1::text::uuid and p.held is null and c.id = p.cause and later.node = c.node and later.property = c.property
         and later.board = c.board and later.at > c.at and later.at < p.due and later.value <> c.value
         and not exists (select from graphboard.observation o join graphboard.rule r on r.id = p.rule
                          where o.board = p.board and o.node = p.target and o.property = r.effect_property and o.value = r.effect_value
                            and o.at <= later.at and o.seen_at >= c.at)
      """,
      [board]
    )

    DB.all(
      """
      update graphboard.prediction p set held = x.held from (
        select q.id, exists (select from graphboard.observation o where o.board = q.board and o.node = q.target and o.property = r.effect_property
                                and o.value = r.effect_value and o.at <= q.due and o.seen_at >= c.at) as held,
               (select max(o.seen_at) from graphboard.observation o where o.board = q.board and o.node = q.target and o.property = r.effect_property) >= q.due as looked
          from graphboard.prediction q join graphboard.observation c on c.id = q.cause join graphboard.rule r on r.id = q.rule
         where q.board = $1::text::uuid and q.held is null) x
       where x.id = p.id and (x.held or x.looked) returning p.id
      """,
      [board]
    )
    |> length()
  end

  @doc "What would come of it if a thing's `property` became `value`: each thing with `p`, how many times that was `seen`, and whether it is `so` already. Nothing is written."
  def expect(by, board, thing, property, value) do
    DB.as(by, fn ->
      case Graph.ids(board, [thing])[thing] do
        nil ->
          {:error, :not_found}

        id ->
          for r <- rules(board, property, value), e <- expected(board, r, id) do
            Map.merge(e, %{
              "property" => r["effect_property"],
              "value" => r["effect_value"],
              "within" => r["within"],
              "rule" => r["name"]
            })
          end
          |> Enum.sort_by(&{&1["distance"], -&1["p"]})
      end
    end)
  end

  @doc """
  Adds a rule to a board (its id), or changes the one of that name:
  `%{"name", "when" => %{"running" => "no"}, "links" => ["depends_on"], "way" => "in", "then" => %{"works" => "no"}, "within" => 10}`.
  """
  def rule(by, board, %{"name" => name, "when" => cause, "then" => effect, "within" => within} = r)
      when map_size(cause) == 1 and map_size(effect) == 1 and is_number(within) do
    [{property, value}] = Map.to_list(cause)
    [{effect_property, effect_value}] = Map.to_list(effect)

    DB.as(by, fn ->
      links = r["links"] || []

      case links -- Enum.map(DB.all("select name from graphboard.term where kind = 'link'"), & &1["name"]) do
        [] ->
          DB.one(
            """
            insert into graphboard.rule (board, name, property, value, links, way, effect_property, effect_value, within, status)
            values ($1::text::uuid, $2, $3, $4, $5, coalesce($6, 'in'), $7, $8, $9, coalesce($10, 'confirmed'))
            on conflict (board, name) do update set property = excluded.property, value = excluded.value, links = excluded.links, way = excluded.way,
              effect_property = excluded.effect_property, effect_value = excluded.effect_value, within = excluded.within, status = excluded.status
            returning id, name
            """,
            [board, name, property, value, links, r["way"], effect_property, effect_value, within, r["status"]]
          )

        unknown ->
          {:error, "there is no kind of link called #{Enum.join(unknown, ", ")}"}
      end
    end)
  end

  def rule(_, _, _), do: {:error, "a rule has a name, one `when`, one `then`, and `within` in seconds"}

  @doc """
  What was learned on a board (its id). `"missing"`: links that were added as `provisional`, since what they would have predicted came at
  least twice, and most times that the thing was acted on. `"doubtful"`: direct links whose promise was looked for at least three times and never came.
  """
  def learn(by, board) do
    DB.as(by, fn ->
      settle(board)

      %{
        "missing" => board |> unforeseen() |> nearest() |> Enum.flat_map(&link(board, &1)),
        "doubtful" => Enum.map(doubtful(board), &Map.drop(&1, ["source_id", "target_id"]))
      }
    end)
  end

  # what came after an act, within a rule's time, of a thing that the rule did not lead to; `n` times out of the `of` that it could have
  defp unforeseen(board) do
    DB.all(
      """
      with acts as (
        select r.id as rule, r.links[1] as relation, r.links, r.way, r.effect_property, r.effect_value, r.within, a.node, a.at, a.id
          from graphboard.rule r join graphboard.observation a on a.board = r.board and a.property = r.property and a.value = r.value and a.acted
         where r.board = $1::text::uuid and r.status <> 'retired' and r.links <> '{}'),
      watched as (
        -- a time counts only if the thing was not so before, and was looked at afterwards
        select c.*, t.node as target,
               exists (select from graphboard.observation o where o.board = $1::text::uuid and o.node = t.node and o.property = c.effect_property and o.value = c.effect_value
                          and not o.acted and o.at > c.at and o.at <= c.at + make_interval(secs => c.within)) as came
          from acts c join lateral (select distinct o.node from graphboard.observation o where o.board = $1::text::uuid and o.property = c.effect_property and o.node <> c.node) t on true
         where (select o.value from graphboard.observation o where o.board = $1::text::uuid and o.node = t.node and o.property = c.effect_property and o.at <= c.at order by o.at desc, o.id desc limit 1) <> c.effect_value
           and exists (select from graphboard.observation o where o.board = $1::text::uuid and o.node = t.node and o.property = c.effect_property and o.seen_at > c.at)
           and not exists (select from graphboard.prediction p where p.cause = c.id and p.rule = c.rule and p.target = t.node))
      select rule, relation, links, way, node as source, target, count(*) filter (where came) as n, count(*) as "of" from watched
       group by 1, 2, 3, 4, 5, 6 having count(*) filter (where came) >= 2 and count(*) filter (where came) >= 0.7 * count(*)
      """,
      [board]
    )
  end

  # of those, the ones that no other explains: when the page failed with the gateway since it depends on the assistant, that one is missing
  defp nearest(found) do
    Enum.reject(found, fn f ->
      Enum.any?(found, fn g ->
        g["source"] == f["source"] and g["target"] != f["target"] and
          Enum.any?(Graph.around([g["target"]], 20, 2_000, g["links"], g["way"])["nodes"], &(&1["id"] == f["target"]))
      end)
    end)
  end

  # nothing when it is there already, also when a person took it back (`retired`)
  defp link(board, f) do
    {a, b} = if f["way"] == "out", do: {f["source"], f["target"]}, else: {f["target"], f["source"]}

    DB.all(
      """
      with new as (
        insert into graphboard.edge (board, source, target, relation, props, status, origin)
        values ($1::text::uuid, $2::text::uuid, $3::text::uuid, $4, $5, 'provisional', 'learned')
        on conflict (source, relation, target, board) do nothing returning source, relation, target)
      select a.name as source, new.relation, b.name as target, $6::int as seen, $7::int as "of"
        from new join graphboard.node a on a.id = new.source join graphboard.node b on b.id = new.target
      """,
      [board, a, b, f["relation"], %{"seen" => f["n"], "of" => f["of"]}, f["n"], f["of"]]
    )
  end

  defp doubtful(board) do
    DB.all(
      """
      select a.name as source, r.links, r.way, b.name as target, count(*) as looked, p.source as source_id, p.target as target_id from graphboard.prediction p join graphboard.rule r on r.id = p.rule
        join graphboard.node a on a.id = p.source join graphboard.node b on b.id = p.target
       where p.board = $1::text::uuid and p.distance = 1 and p.held is not null
         and exists (select from graphboard.edge e where e.status <> 'retired' and e.relation = any(r.links)
                        and e.source in (p.source, p.target) and e.target in (p.source, p.target))
       group by 1, 2, 3, 4, 6, 7 having count(*) >= 3 and count(*) filter (where p.held) = 0
      """,
      [board]
    )
  end

  @doc false
  # inside `DB.as/2`, and nothing is written: what was learned that concerns this thing (its `id` and `board`). `"links"`: each link that
  # `learn/2` added and that waits for a person (`waiting`, with `seen` and `of`), or whose promise never came (`looked`, the most times
  # that any rule looked), or both; with `write` where this person may change it. `"scores"`: as `score/3`, of the rules that have
  # predicted something of it or from it.
  def of_thing(%{"id" => id, "board" => board}) do
    # by the rule's `way`: what is done to the one end is expected of the other
    never =
      for d <- doubtful(board), id in [d["source_id"], d["target_id"]], reduce: %{} do
        found ->
          link =
            DB.all(
              "select id from graphboard.edge where status <> 'retired' and relation = any($1) and source in ($2::text::uuid, $3::text::uuid) and target in ($2::text::uuid, $3::text::uuid)",
              [d["links"], d["source_id"], d["target_id"]]
            )

          Enum.reduce(link, found, fn %{"id" => edge}, acc ->
            Map.update(acc, edge, d["looked"], &max(&1, d["looked"]))
          end)
      end

    links =
      DB.all(
        """
        select e.id, e.source, a.name as source_name, e.relation, e.target, b.name as target_name, e.board,
               e.origin = 'learned' and e.status = 'provisional' as waiting, e.props->>'seen' as seen, e.props->>'of' as "of",
               e.board in (select graphboard.may(2)) as write
          from graphboard.edge e join graphboard.node a on a.id = e.source join graphboard.node b on b.id = e.target
         where e.id = any($2::text[]::uuid[])
            or (e.origin = 'learned' and e.status = 'provisional' and $1::text::uuid in (e.source, e.target))
         order by waiting desc, a.name, e.relation, b.name
        """,
        [id, Map.keys(never)]
      )

    %{"links" => Enum.map(links, &Map.put(&1, "looked", never[&1["id"]])), "scores" => scores(board, id)}
  end

  @doc "How good the predictions on a board (its id) were, for each rule: how many were settled, how many held, and the mean of (p - what came)², where 0 is perfect."
  def score(by, board) do
    DB.as(by, fn ->
      settle(board)
      scores(board, nil)
    end)
  end

  # of all rules, or of those that have predicted something of this thing or from it
  defp scores(board, thing) do
    DB.all(
      """
      select r.name, count(*) as settled, count(*) filter (where p.held) as held, avg((p.p - p.held::int) ^ 2)::float8 as brier
        from graphboard.prediction p join graphboard.rule r on r.id = p.rule
       where p.board = $1::text::uuid and p.held is not null
         and ($2::text is null or p.rule in (select rule from graphboard.prediction where $2::text::uuid in (source, target)))
       group by 1 order by 1
      """,
      [board, thing]
    )
  end
end

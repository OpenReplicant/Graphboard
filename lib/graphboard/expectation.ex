defmodule Graphboard.Expectation do
  @moduledoc """
  What should be so, and is not. An expectation is said once, of all things of a kind, and is one of three:

  | | for example | how a thing stands |
  | --- | --- | --- |
  | `from`, `days` and `until` | an invoice is paid within 30 days | `met`, `met_late`, `waiting`, `late` |
  | `until` alone | each part has an owner; the gateway works | `met`, `missing` |
  | `from` and `days` alone | a payment comes at least every 7 days | `waiting`, `late` |

      %{"name" => "paid within 30 days",
        "of" => %{"type" => "Row", "part_of" => ["Table", "office/invoices.xlsx#Invoices"], "unless" => %{"Status" => ["void"]}},
        "from" => "Issued", "days" => 30, "until" => "Paid on", "alike" => "Customer"}

      %{"name" => "works", "of" => %{"type" => "Component", "where" => %{"running" => "yes"}}, "until" => %{"property" => "works", "is" => "yes"}}

      %{"name" => "payments come", "of" => %{"type" => "Table", "key" => "office/payments.csv#payments"},
        "from" => %{"link" => "part_of", "property" => "Date"}, "days" => 7}

  - `of`: the kind of thing (`type`), if need be a single one (`key`), what it is `part_of`, and values that it has (`where`) or has not (`unless`).
  - `from` and `until`: a property; or what is linked to it, `%{"link" => "refers_to", "way" => "in", "part_of" => ["Table", KEY], "property" => "Date"}`, which
    is there when a payment refers to the invoice (`way` is `in` when it is not said). `until` may also be a property that `is` one of some values. That, and a link
    without a `property`, has no day: when it is so, it counts as done in time. Only what is on the same board counts, links too.
  - `days`: so many from the day in `from`, of several the last one. For a day that is itself the end, such as `"Due"`, it is 0.
  - `dates`: `"dmy"` or `"mdy"`, how 03/04/2026 is read. Without it such a day is `unreadable`, and nothing is said to be late because of it.
  - `alike`: a property by which things are compared, so that what is late comes with how it usually goes, for this customer.
  - `active`: false ends it.

  A thing of which somebody said when it will be so has that day in its property `expected by: NAME`, the name of the expectation. Until it has passed the
  thing is `waiting`; the action `expect it later` sets it (`Graphboard.Action`). Whether it was in time is still told by the first day (`first_due`).

  When what it names (`key`, `part_of`) is not on the board, `error` says so.

  A property is what was last observed of the thing (`Graphboard.World.observe/3`), or what it says itself: in its `cells`, when it is a row, or among its
  properties. How a thing stands is worked out each time from what is known now (`priv/sql/017_expectations.sql`). What is `late` or `missing` has a
  `Discrepancy` in the graph, `about` the thing, for as long as it is: so it is on the page, and coming and going it is a change like any other, for
  the steps that want it.

  A rule of `Graphboard.World` says what follows from something that happened, within seconds, and learns how often it does. This says what should be so.
  """
  alias Graphboard.{DB, Graph}

  # what one answer has at the most of what is late, and how many things are added at once
  @most 200
  @at_once 2_000
  # how long one check may take, in ms: the first may add some thousands
  @check 120_000
  # the most expectations of one board, since they are checked one after another
  @each_board 200

  @doc "Adds an expectation to a board (its id), or changes the one of that name, and checks it: as `standing/4` says it. With `\"try\" => true` nothing is kept."
  def set(by, board, spec) when is_map(spec) do
    with {:ok, row} <- row(spec) do
      if spec["try"] == true, do: tried(by, board, row), else: kept(by, board, row)
    end
  end

  def set(_, _, _), do: {:error, "an expectation has a name, `of`, and `from` with `days`, or `until`, or all of these"}

  # an error undoes all of it
  defp tried(by, board, row) do
    case DB.as(by, fn -> with(%{} = e <- save(board, row), do: {:error, {:tried, standing_of(e, today())}}) end) do
      {:error, {:tried, answer}} -> {:ok, answer}
      error -> error
    end
  end

  defp kept(by, board, row) do
    with {:ok, %{"id" => id} = e} <- DB.as(by, fn -> save(board, row) end),
         :ok <- check(%{"id" => id, "board" => board, "by" => by}, today_as(by)) do
      DB.as(by, fn -> standing_of(e, today()) end)
    end
  end

  defp save(board, [name | _] = row) do
    links = for %{"link" => link} <- row, do: link
    known = for %{"name" => n} <- DB.all("select name from graphboard.term where kind = 'link'"), do: n

    %{"n" => others} =
      DB.one("select count(*) as n from graphboard.expectation where board = $1::text::uuid and name <> $2", [
        board,
        name
      ])

    cond do
      links -- known != [] -> {:error, "there is no kind of link called #{Enum.join(links -- known, ", ")}"}
      others >= @each_board -> {:error, "a board has at most #{@each_board} expectations"}
      true -> saved(board, row)
    end
  end

  defp saved(board, row) do
    DB.one(
      """
      insert into graphboard.expectation (board, name, type, key, part_of, fits, unless, start, days, done, day_order, alike, active)
      values ($1::text::uuid, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
      on conflict (board, name) do update set type = excluded.type, key = excluded.key, part_of = excluded.part_of, fits = excluded.fits, unless = excluded.unless,
        start = excluded.start, days = excluded.days, done = excluded.done, day_order = excluded.day_order, alike = excluded.alike,
        active = excluded.active, by = graphboard.me()
      returning id, name, active, by, type, key, part_of, start, done, board
      """,
      [board | row]
    )
  end

  defp row(s) do
    of = s["of"]

    with {_, true} <- {"a name of at most 100 characters", text?(s["name"])},
         {_, true} <- {"`of`, with a `type`", is_map(of) and text?(of["type"])},
         {_, true} <-
           {"`of` with another `type`: of a Discrepancy nothing is expected, or each would be the cause of the next",
            of["type"] != "Discrepancy"},
         {_, true} <- {"`part_of` as a kind and a key", pair?(of["part_of"])},
         {_, true} <- {"a `key` as text", of["key"] == nil or is_binary(of["key"])},
         {_, {:ok, fits}} <- {"`where` as properties with their values", values(of["where"])},
         {_, {:ok, unless}} <- {"`unless` as properties with their values", values(of["unless"])},
         {_, {:ok, start}} <- {"`from`: a property with a day, or a `link` with one", from(s["from"])},
         {_, true} <-
           {"`days` with `from`, a whole number up to 3650",
            if(start, do: is_integer(s["days"]) and s["days"] in 0..3650, else: s["days"] == nil)},
         {_, {:ok, done}} <- {"`until`: a property, one with `is`, or a `link`", until(s["until"])},
         {_, true} <- {"`from` with `days`, or `until`, or all of these", start != nil or done != nil},
         {_, true} <- {"`dates` as dmy or mdy", s["dates"] in [nil, "dmy", "mdy"]},
         {_, true} <- {"`alike` as a property", s["alike"] == nil or text?(s["alike"])},
         {_, true} <- {"`active` as true or false", s["active"] in [nil, true, false]} do
      {:ok,
       [
         s["name"],
         of["type"],
         of["key"],
         of["part_of"],
         fits,
         unless,
         start,
         s["days"],
         done,
         s["dates"],
         s["alike"],
         s["active"] != false
       ]}
    else
      {what, _} -> {:error, "an expectation has #{what}"}
    end
  end

  # a day: so not one of some values, and with a link only by a property
  defp from(%{"is" => _}), do: :error
  defp from(%{"link" => _} = f) when not is_map_key(f, "property"), do: :error
  defp from(f), do: until(f)

  defp until(nil), do: {:ok, nil}
  defp until(p) when is_binary(p), do: until(%{"property" => p})

  defp until(%{"link" => link} = u) do
    if text?(link) and u["way"] in [nil, "in", "out"] and pair?(u["part_of"]) and
         (u["property"] == nil or text?(u["property"])) and Map.keys(u) -- ~w(link way part_of property) == [],
       do: {:ok, u |> Map.reject(fn {_, v} -> v == nil end) |> Map.put_new("way", "in")},
       else: :error
  end

  defp until(%{"property" => p, "is" => is}) do
    with true <- text?(p),
         {:ok, %{^p => is}} <- values(%{p => is}),
         do: {:ok, %{"property" => p, "is" => is}},
         else: (_ -> :error)
  end

  defp until(%{"property" => p} = u) when map_size(u) == 1, do: if(text?(p), do: {:ok, u}, else: :error)
  defp until(_), do: :error

  defp values(nil), do: {:ok, %{}}

  defp values(wanted) when is_map(wanted) and map_size(wanted) <= 20 do
    wanted =
      Map.new(wanted, fn {k, v} ->
        {k, v |> List.wrap() |> Enum.map(&if(is_binary(&1), do: &1, else: JSON.encode!(&1)))}
      end)

    if Enum.all?(wanted, fn {k, v} -> text?(k) and v != [] and length(v) <= 50 end), do: {:ok, wanted}, else: :error
  end

  defp values(_), do: :error

  defp text?(t), do: is_binary(t) and t != "" and String.length(t) <= 100
  defp pair?(nil), do: true
  defp pair?([type, key]), do: text?(type) and is_binary(key)
  defp pair?(_), do: false

  @doc """
  How it stands with the expectations of a board (its id), or the one of this name. Of each: how many things are `met`, `met_late`, `waiting`, `late`,
  `missing`, `undated` and `unreadable` (with some `examples` of what was not understood); how many days it `usually` takes; and the `discrepancies`, what is
  late or missing, the longest first, each with how it went with those that are `alike`.
  """
  def standing(by, board, name \\ nil, today \\ nil) do
    DB.as(by, fn ->
      found =
        DB.all(
          "select id, name, active, error, by, type, key, part_of, start, done, board from graphboard.expectation where board = $1::text::uuid and ($2::text is null or name = $2) order by name",
          [board, name]
        )

      if found == [] and name,
        do: {:error, :not_found},
        else: %{"expectations" => Enum.map(found, &standing_of(&1, today || today()))}
    end)
  end

  @doc false
  # inside `DB.as/2`: how this thing (a row of `node`, with its `id`, `type`, `key` and `board`) stands with each expectation that is of it
  def of_thing(node) do
    DB.all(
      """
      select e.name, x.state, x.started, x.due, x.done_on
        from graphboard.expectation e, lateral graphboard.expected(e.id, $5) x
       where e.board = $1::text::uuid and e.active and e.type = $2 and (e.key is null or e.key = $3) and x.node = $4::text::uuid
       order by array_position(array['late', 'missing', 'unreadable', 'waiting', 'undated', 'met_late', 'met'], x.state), e.name
      """,
      [node["board"], node["type"], node["key"], node["id"], today()]
    )
  end

  defp standing_of(e, today) do
    rows = DB.all("select * from graphboard.expected($1::text::uuid, $2)", [e["id"], today])

    amiss =
      rows
      |> Enum.filter(&(&1["state"] in ["late", "missing"]))
      |> Enum.sort_by(&{&1["due"] && Date.to_gregorian_days(&1["due"]), &1["key"]})

    alike = rows |> Enum.filter(& &1["alike"]) |> Enum.group_by(& &1["alike"])
    states = Enum.frequencies_by(rows, & &1["state"])

    %{
      "name" => e["name"],
      "active" => e["active"],
      "today" => today,
      "things" => Map.merge(Map.new(~w(met met_late waiting late missing undated unreadable), &{&1, 0}), states),
      "usually" => usually(rows),
      "examples" =>
        rows |> Enum.filter(&(&1["state"] == "unreadable")) |> Enum.map(& &1["bad"]) |> Enum.uniq() |> Enum.take(3),
      "discrepancies" =>
        for l <- Enum.take(amiss, @most) do
          l
          |> Map.take(["type", "key", "name", "state"])
          |> Map.put("id", l["node"])
          |> Map.merge(
            if l["due"],
              do: %{"from" => l["started"], "due" => l["due"], "days_late" => Date.diff(today, l["due"])},
              else: %{}
          )
          # it was to be later, and that day has passed too
          |> Map.merge(if(l["first_due"] != l["due"], do: %{"first_due" => l["first_due"]}, else: %{}))
          |> Map.merge(
            if l["alike"], do: %{"alike" => Map.put(usually(alike[l["alike"]]), "is", l["alike"])}, else: %{}
          )
        end,
      "error" =>
        cond do
          e["by"] == nil -> "whoever made it is gone, so it is not checked: set it again"
          e["error"] -> e["error"]
          true -> absent(e["board"], e)
        end
    }
  end

  # the days that it took, the middle one of all; and how many of those whose time is over were in time
  defp usually(rows) do
    took = for %{"done_on" => %Date{} = done, "started" => %Date{} = from} <- rows, do: Date.diff(done, from)
    states = Enum.frequencies_by(rows, & &1["state"])
    in_time = states["met"] || 0

    %{
      "days" => if(took != [], do: took |> Enum.sort() |> Enum.at(div(length(took), 2))),
      "in_time" => in_time,
      "of" => in_time + (states["met_late"] || 0) + (states["late"] || 0) + (states["missing"] || 0)
    }
  end

  @doc false
  # `e` has the `id`, the `board` and `by` whose rights it is checked with. What is late or missing gets its discrepancy, and what is no longer so loses
  # it: all in one transaction, and one check of an expectation at a time, so that none writes what another has just taken away.
  def check(%{"id" => id, "board" => board, "by" => by}, today) do
    case DB.as(by, fn -> checked_now(id, board, today) end, @check) do
      {:ok, {to, why}} -> mark(id, to, today, why)
      # there is no turn just now, and there will be
      {:error, :busy} -> {:error, :busy}
      {:error, why} -> failed(id, today, why)
    end
  rescue
    e in DBConnection.ConnectionError ->
      failed(id, today, "it took too long, or the database was away: #{Exception.message(e)}")
  end

  defp checked_now(id, board, today) do
    DB.all("select pg_advisory_xact_lock(hashtextextended('expectation ' || $1, 0))::text", [id])

    # before it is worked out, so that what comes meanwhile is looked at the next time
    to =
      DB.one(
        "select pg_snapshot_xmin(pg_current_snapshot())::text as tx, (select coalesce(max(id), 0) from graphboard.observation where board = $1::text::uuid) as seen",
        [board]
      )

    e =
      DB.one(
        "select name, active, type, key, part_of, start, done from graphboard.expectation where id = $1::text::uuid and board in (select graphboard.may(2))",
        [id]
      )

    if e do
      amiss = if e["active"], do: amiss(id, today, e["name"]), else: %{}
      there = there(board, e["name"])
      gone = for {key, _} <- there, not is_map_key(amiss, key), do: key
      new = for {key, l} <- amiss, there[key] != {:due, l["due"] && Date.to_iso8601(l["due"])}, do: {key, l}

      if gone != [],
        do:
          DB.all(
            "delete from graphboard.node where board = $1::text::uuid and type = 'Discrepancy' and key = any($2)",
            [board, gone]
          )

      for some <- new |> Enum.sort() |> Enum.chunk_every(@at_once), do: Graph.put(board, discrepancies(e["name"], some))
      {to, absent(board, e)}
    else
      {:error, :forbidden}
    end
  end

  defp amiss(id, today, name) do
    sql =
      "select type, key, name, started, due from graphboard.expected($1::text::uuid, $2) where state in ('late', 'missing')"

    for l <- DB.all(sql, [id, today]), into: %{}, do: {"expected: #{name}: #{l["type"]} #{short(l["key"])}", l}
  end

  @doc false
  # inside `DB.as/2`: whether this thing is late or missing now. What no expectation says is taken as it is written
  def amiss?(board, name, thing) do
    sql = "select id from graphboard.expectation where board = $1::text::uuid and name = $2 and active"

    case is_binary(name) && DB.one(sql, [board, name]) do
      %{"id" => id} ->
        DB.one(
          "select exists (select from graphboard.expected($1::text::uuid, $2) where type = $3 and key = $4 and state in ('late', 'missing')) as amiss",
          [id, today(), thing["type"], thing["key"]]
        )["amiss"]

      _ ->
        true
    end
  end

  # an index of Postgres takes no more than some 2,700 bytes
  defp short(key) when byte_size(key) <= 1_000, do: key
  defp short(key), do: :sha256 |> :crypto.hash(key) |> Base.encode16(case: :lower)

  # those that there are, each with its day; not so one that has lost its link, when its thing was forgotten and has come back
  defp there(board, name) do
    sql = """
    select n.key, n.props->>'due' as due, exists (select from graphboard.edge e where e.source = n.id and e.relation = 'about') as about
      from graphboard.node n where n.board = $1::text::uuid and n.type = 'Discrepancy' and n.props->>'expectation' = $2
    """

    for d <- DB.all(sql, [board, name]), into: %{}, do: {d["key"], if(d["about"], do: {:due, d["due"]}, else: :loose)}
  end

  defp discrepancies(name, some) do
    %{
      "origin" => "expectation",
      "nodes" =>
        for {key, l} <- some do
          due = l["due"]
          # also those that are null, since what a thing had before stays unless it is said
          props = %{"expectation" => name, "from" => l["started"], "due" => due, "title" => due && "was due on #{due}"}
          called = if due, do: "late", else: "not as expected"

          %{
            "type" => "Discrepancy",
            "key" => key,
            "name" => "#{String.slice(l["name"], 0, 200)} is #{called}: #{name}",
            "props" => props
          }
        end,
      "edges" =>
        for(
          {key, l} <- some,
          do: %{"source" => ["Discrepancy", key], "relation" => "about", "target" => [l["type"], l["key"]]}
        )
    }
  end

  # what it names that is not there: then nothing is expected of anything, and nobody would notice
  defp absent(board, e) do
    named =
      [e["key"] && [e["type"], e["key"]], e["part_of"], e["start"]["part_of"], e["done"]["part_of"]]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    known = Graph.ids(board, named)

    case Enum.reject(named, &known[&1]) do
      [] -> nil
      none -> "it is of what is not on this board: #{Enum.map_join(none, ", ", &Enum.join(&1, " "))}"
    end
  end

  defp failed(id, today, why) do
    said =
      if why == :forbidden,
        do: "whoever made it may no longer write to this board",
        else: if(is_binary(why), do: why, else: inspect(why))

    mark(id, %{"tx" => nil, "seen" => nil}, today, said)
    {:error, why}
  end

  defp mark(id, to, today, why) do
    DB.system(
      "select graphboard.expectation_checked($1::text::uuid, coalesce($2::text::xid8, pg_snapshot_xmin(pg_current_snapshot())), $3, $4, $5)::text",
      [id, to["tx"], to["seen"], today, why]
    )

    :ok
  end

  defp today, do: DB.one(today_sql(), [zone()])["today"]

  defp today_as(by) do
    {:ok, today} = DB.as(by, &today/0)
    today
  end

  @doc false
  # the day it is where `:time_zone` is: something due today is not late at four in the afternoon because it is tomorrow in London
  def today_here, do: today_sql() |> DB.system([zone()]) |> hd() |> Map.fetch!("today")

  defp today_sql, do: "select (now() at time zone $1)::date as today"
  defp zone, do: Application.get_env(:graphboard, :time_zone, "UTC")
end

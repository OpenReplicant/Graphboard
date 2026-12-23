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
    is there when a payment refers to the invoice (`way` is `in` when it is not said). `until` may also be a property that `is` one of some values.
  - `days`: so many from the day in `from`, of several the last one. For a day that is itself the end, such as `"Due"`, it is 0.
  - `dates`: `"dmy"` or `"mdy"`, how 03/04/2026 is read. Without it such a day is `unreadable`, and nothing is said to be late because of it.
  - `alike`: a property by which things are compared, so that what is late comes with how it usually goes, for this customer.
  - `active`: false ends it.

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

  @doc "Adds an expectation to a board (its id), or changes the one of that name, and checks it: as `standing/4` says it. With `\"try\" => true` nothing is kept."
  def set(by, board, spec) when is_map(spec) do
    with {:ok, row} <- row(spec) do
      if spec["try"] == true, do: tried(by, board, row), else: kept(by, board, row)
    end
  end

  def set(_, _, _), do: {:error, "an expectation has a name, `of`, and `from` with `days`, or `until`, or all of these"}

  # an error undoes all of it
  defp tried(by, board, row) do
    case DB.as(by, fn -> {:error, {:tried, board |> save(row) |> standing_of(today())}} end) do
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

  defp save(board, row) do
    DB.one(
      """
      insert into graphboard.expectation (board, name, type, key, part_of, fits, unless, start, days, done, day_order, alike, active)
      values ($1::text::uuid, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
      on conflict (board, name) do update set type = excluded.type, key = excluded.key, part_of = excluded.part_of, fits = excluded.fits, unless = excluded.unless,
        start = excluded.start, days = excluded.days, done = excluded.done, day_order = excluded.day_order, alike = excluded.alike,
        active = excluded.active, by = graphboard.me()
      returning id, name, active, error, by
      """,
      [board | row]
    )
  end

  defp row(s) do
    of = s["of"]

    with {_, true} <- {"a name of at most 100 characters", text?(s["name"])},
         {_, true} <- {"`of`, with a `type`", is_map(of) and text?(of["type"])},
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
          "select id, name, active, error, by from graphboard.expectation where board = $1::text::uuid and ($2::text is null or name = $2) order by name",
          [board, name]
        )

      if found == [] and name,
        do: {:error, :not_found},
        else: %{"expectations" => Enum.map(found, &standing_of(&1, today || today()))}
    end)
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
          |> Map.merge(
            if l["alike"], do: %{"alike" => Map.put(usually(alike[l["alike"]]), "is", l["alike"])}, else: %{}
          )
        end,
      "error" => if(e["by"], do: e["error"], else: "whoever made it is gone, so it is not checked: set it again")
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
  # `e` has the `id`, the `board` and `by` whose rights it is checked. What is late gets its discrepancy, and what is no longer late loses it.
  def check(%{"id" => id, "board" => board, "by" => by}, today) do
    looked =
      DB.as(by, fn ->
        %{"tx" => tx} = DB.one("select pg_snapshot_xmin(pg_current_snapshot())::text as tx")
        # before it is worked out, so that what comes meanwhile is looked at the next time
        %{"seen" => seen} =
          DB.one("select coalesce(max(id), 0) as seen from graphboard.observation where board = $1::text::uuid", [board])

        case DB.one(
               "select e.name, e.active, b.name as board from graphboard.expectation e join graphboard.board b on b.id = e.board where e.id = $1::text::uuid",
               [id]
             ) do
          nil ->
            {:error, :forbidden}

          e ->
            late =
              if e["active"],
                do:
                  DB.all(
                    "select type, key, name, started, due from graphboard.expected($1::text::uuid, $2) where state in ('late', 'missing')",
                    [id, today]
                  ),
                else: []

            there =
              DB.all(
                "select key, props->>'due' as due from graphboard.node where board = $1::text::uuid and type = 'Discrepancy' and props->>'expectation' = $2",
                [board, e["name"]]
              )

            {{tx, seen}, e, late, Map.new(there, &{&1["key"], &1["due"]})}
        end
      end)

    case looked do
      {:ok, {to, e, late, there}} ->
        late = Map.new(late, &{"expected: #{e["name"]}: #{&1["type"]} #{&1["key"]}", &1})
        gone = for {key, _} <- there, not is_map_key(late, key), do: ["Discrepancy", key]

        new =
          for {key, l} <- late,
              not is_map_key(there, key) or there[key] != (l["due"] && Date.to_iso8601(l["due"])),
              do: {key, l}

        with {:ok, _} <- if(gone == [], do: {:ok, 0}, else: Graph.forget(by, e["board"], %{"nodes" => gone})),
             :ok <- add(by, board, e["name"], new),
             do: checked(id, to, today, nil),
             else: ({:error, why} -> failed(id, to, today, why))

      # there is no turn just now, and there will be
      {:error, :busy} ->
        {:error, :busy}

      {:error, why} ->
        failed(id, {nil, nil}, today, why)
    end
  end

  defp add(by, board, name, new) do
    new
    |> Enum.sort()
    |> Enum.chunk_every(@at_once)
    |> Enum.reduce_while(:ok, fn some, :ok ->
      what = %{
        "origin" => "expectation",
        "nodes" =>
          for {key, l} <- some do
            {called, more} =
              if l["due"],
                do: {"late", %{"from" => l["started"], "due" => l["due"], "title" => "was due on #{l["due"]}"}},
                else: {"not as expected", %{}}

            props = Map.put(more, "expectation", name)

            %{"type" => "Discrepancy", "key" => key, "name" => "#{l["name"]} is #{called}: #{name}", "props" => props}
          end,
        "edges" =>
          for(
            {key, l} <- some,
            do: %{"source" => ["Discrepancy", key], "relation" => "about", "target" => [l["type"], l["key"]]}
          )
      }

      case Graph.add(by, board, what) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp failed(_, _, _, :busy), do: {:error, :busy}

  defp failed(id, to, today, why) do
    said =
      if why == :forbidden,
        do: "whoever made it may no longer write to this board",
        else: if(is_binary(why), do: why, else: inspect(why))

    checked(id, to, today, said)
    {:error, why}
  end

  defp checked(id, {tx, seen}, today, why) do
    DB.system(
      "select graphboard.expectation_checked($1::text::uuid, coalesce($2::text::xid8, pg_snapshot_xmin(pg_current_snapshot())), $3, $4, $5)::text",
      [id, tx, seen, today, why]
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

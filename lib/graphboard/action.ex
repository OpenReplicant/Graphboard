defmodule Graphboard.Action do
  @moduledoc """
  What may be done about a thing, and what was. An action is of a kind of thing and is said once, by an admin; a board turns on those it wants. The
  same one is a button for a person and a tool for an agent, with the same rules.

      %{"name" => "expect it later", "of" => %{"type" => "Discrepancy"}, "about" => "Somebody has said when it will be so ...",
        "inputs" => [%{"name" => "day", "kind" => "day", "least" => "today", "about" => "the day that was named"}],
        "does" => [%{"set" => "expected by: {thing.expectation}", "to" => "{day}", "on" => "about"}]}

  - `of`: the kind of thing (`type`), or a wider one and then all that are narrower, and values that it has (`where`) or has not (`unless`), as in `Graphboard.Expectation`.
  - `inputs`: each a `name`, a `kind` (`text`, `number`, `day`, or `choice` with its `choices`), `about`, and `required` (true). A day may have
    `"least" => "today"`, and a text the `most` characters that it may have.
  - `many` (false): it may wait for a yes more than once for the same thing, with other inputs; what was refused is not proposed again by an agent.
  - `does`, in order: `set` a property `to` a value, as something that was done (`Graphboard.World`), so that it is known since when, by whom, and what
    it was before; or `add` things and links, as `Graphboard.Graph.add/3` takes them. In their texts `{day}` is an input, `{thing.name}` what the thing
    says of itself (`name`, `type`, `key`, or a property), and `{about.name}` the same of the thing that a `Discrepancy` is about; for any other
    thing both are the thing itself. `on` is `thing` or `about`. Without any of these, a yes is all that is done.

  **Who may.** On a board, `ask` says whose doing waits for the yes of a person: of `agents`, or of `everyone`, and then it is another person's.
  `propose` is the least that one who proposes may do there: with `read`, an agent may propose and change nothing. A yes takes `write`, and what is done is
  done with the rights of whoever says it. The rules are in `priv/sql/018_actions.sql`.

  What was proposed, done and dismissed is kept (`acts/3`), with who, when and why, and what was changed before the yes. What was done is also an
  `Action` in the graph, `about` the thing.
  """
  alias Graphboard.{Expectation, DB, Graph, World}

  @kinds ~w(text number day choice)
  @most_text 10_000

  @doc "Adds an action or brings it up to date, for an admin."
  def define(by, spec) when is_map(spec) do
    with {:ok, row} <- row(spec) do
      DB.as(by, fn ->
        DB.one(
          """
          insert into graphboard.action (name, type, fits, unless, about, inputs, does, many) values ($1, $2, $3, $4, $5, $6, $7, $8)
          on conflict (name) do update set type = excluded.type, fits = excluded.fits, unless = excluded.unless, about = excluded.about,
            inputs = excluded.inputs, does = excluded.does, many = excluded.many
          returning name
          """,
          row
        ) || {:error, :forbidden}
      end)
    end
  end

  def define(_, _), do: {:error, "an action has a name, `of`, `about`, `inputs` and `does`"}

  defp row(s) do
    of = s["of"]
    inputs = List.wrap(s["inputs"])

    with {_, true} <-
           {"a name of small letters, at most 60",
            is_binary(s["name"]) and s["name"] =~ ~r/\A[a-z0-9][a-z0-9 _.-]{0,59}\z/},
         {_, true} <- {"`of`, with a `type`", is_map(of) and is_binary(of["type"])},
         {_, {:ok, fits}} <- {"`where` as properties with their values", values(of["where"])},
         {_, {:ok, unless}} <- {"`unless` as properties with their values", values(of["unless"])},
         {_, true} <- {"`about`: what it is for, in at most 500 characters", text?(s["about"], 500)},
         {_, true} <-
           {"`inputs`, each with a `name` of small letters, a `kind` (#{Enum.join(@kinds, ", ")}) and `about`, and each name once",
            Enum.all?(inputs, &input?/1) and Enum.uniq_by(inputs, & &1["name"]) == inputs},
         does = List.wrap(s["does"]),
         {_, true} <- {"`does`: each a `set` with `to`, or an `add`", Enum.all?(does, &effect?/1)},
         {_, true} <- {"`many`: true or false", s["many"] in [nil, true, false]},
         {_, []} <- {"in `does` only inputs that it has", asked(does) -- Enum.map(inputs, & &1["name"])} do
      {:ok, [s["name"], of["type"], fits, unless, s["about"], inputs, does, s["many"] == true]}
    else
      {what, _} -> {:error, "an action has #{what}"}
    end
  end

  # these say something else in the graph
  defp input?(%{"name" => name, "kind" => kind} = i) when is_binary(name) do
    name =~ ~r/\A[a-z][a-z0-9_]{0,39}\z/ and name not in ~w(title labels by date action) and kind in @kinds and
      text?(i["about"], 300) and
      i["required"] in [nil, true, false] and (i["least"] == nil or (kind == "day" and i["least"] == "today")) and
      (i["most"] == nil or (kind == "text" and i["most"] in 1..@most_text)) and
      (kind != "choice" or (is_list(i["choices"]) and i["choices"] != [] and Enum.all?(i["choices"], &text?(&1, 200))))
  end

  defp input?(_), do: false

  defp effect?(%{"set" => property, "to" => value} = e),
    do:
      text?(property, 120) and is_binary(value) and e["on"] in [nil, "thing", "about"] and
        Map.keys(e) -- ~w(set to on) == []

  defp effect?(%{"add" => what} = e),
    do:
      is_map(what) and map_size(e) == 1 and Map.keys(what) -- ~w(nodes edges) == [] and
        Enum.all?(what, fn {_, l} -> is_list(l) and Enum.all?(l, &is_map/1) end)

  defp effect?(_), do: false

  # the inputs that these name, in any text of them
  defp asked(text) when is_binary(text),
    do: for([_, name] <- Regex.scan(~r/\{([^{}]+)\}/, text), not String.contains?(name, "."), do: name)

  defp asked(list) when is_list(list), do: list |> Enum.flat_map(&asked/1) |> Enum.uniq()
  defp asked(map) when is_map(map), do: map |> Map.values() |> asked()
  defp asked(_), do: []

  defp values(nil), do: {:ok, %{}}

  defp values(wanted) when is_map(wanted) do
    wanted = Map.new(wanted, fn {k, v} -> {k, List.wrap(v)} end)
    if Enum.all?(wanted, fn {_, v} -> v != [] and Enum.all?(v, &is_binary/1) end), do: {:ok, wanted}, else: :error
  end

  defp values(_), do: :error

  defp text?(t, most), do: is_binary(t) and String.trim(t) != "" and String.length(t) <= most

  @doc "All actions that there are; with a board (its id), each with how it is turned on there, `ask` and `propose`, or `\"on\" => false`."
  def list(by, board \\ nil) do
    DB.as(by, fn ->
      DB.all(
        """
        select a.name, a.about, a.inputs, a.does, a.many, jsonb_build_object('type', a.type, 'where', a.fits, 'unless', a.unless) as of,
               b.board is not null as on, b.ask, b.propose
          from graphboard.action a left join graphboard.board_action b on b.action = a.name and b.board = $1::text::uuid order by a.name
        """,
        [board]
      )
    end)
  end

  @doc "Turns an action on for a board (its id), with `\"ask\"` (`agents` or `everyone`) and `\"propose\"` (`write` or `read`), or off with `\"on\" => false`. It takes `manage`."
  def allow(by, board, name, how \\ %{}) do
    DB.as(by, fn ->
      cond do
        DB.one("select 1 as yes from graphboard.may(3) m where m = $1::text::uuid", [board]) == nil ->
          {:error, :forbidden}

        DB.one("select 1 as yes from graphboard.action where name = $1", [name]) == nil ->
          {:error, "there is no action called #{name}"}

        how["on"] == false ->
          DB.all("delete from graphboard.board_action where board = $1::text::uuid and action = $2", [board, name])
          %{"action" => name, "on" => false}

        true ->
          DB.one(
            """
            insert into graphboard.board_action as b (board, action, ask, propose) values ($1::text::uuid, $2, coalesce($3, 'agents'), coalesce($4, 'write'))
            on conflict (board, action) do update set ask = coalesce($3, b.ask), propose = coalesce($4, b.propose)
            returning action, true as on, ask, propose
            """,
            [board, name, how["ask"], how["propose"]]
          )
      end
    end)
  end

  @doc """
  The actions that are turned on for this thing (its id) and fit it as it is now, each with `waits`: whether what this one does would wait for a yes. Those for
  what is not as expected about it (`Discrepancy`) are among them, with that one's name (`called`) and id (`thing`).
  """
  def for_thing(by, thing), do: DB.as(by, fn -> may_be_done(thing) end)

  @doc false
  # inside `DB.as/2`
  def may_be_done(thing) do
    DB.all(
      """
      with n as (select n.*, null as called from graphboard.node n where n.id = $1::text::uuid
                 union all select n.*, n.name from graphboard.edge e join graphboard.node n on n.id = e.source and n.board = e.board
                  where e.target = $1::text::uuid and e.relation = 'about' and e.status <> 'retired' and n.type = 'Discrepancy')
      select a.name, a.about, a.inputs, b.ask = 'everyone' or p.kind <> 'person' as waits, n.id as thing, n.called
        from n join graphboard.board_action b on b.board = n.board join graphboard.action a on a.name = b.action and graphboard.is_kind(n.type, a.type)
        join graphboard.principal p on p.id = graphboard.me(), lateral (#{told()}) t
       where graphboard.has_all(t.told, a.fits) and not graphboard.has_one(t.told, a.unless)
         and n.board in (select graphboard.may(case when (b.ask = 'everyone' or p.kind <> 'person') and b.propose = 'read' then 1 else 2 end))
       order by n.called nulls first, a.name
      """,
      [thing]
    )
  end

  @doc "An action as one line for a model: what it is for, and what it is given."
  def in_words(%{"name" => name, "about" => about, "inputs" => inputs} = action) do
    given =
      Enum.map_join(inputs, "; ", fn i ->
        kind =
          case i do
            %{"kind" => "day"} -> "a day such as 2026-12-31#{if i["least"], do: ", not before today"}"
            %{"kind" => "choice"} -> "one of #{Enum.join(i["choices"], ", ")}"
            %{"most" => most} -> "text of at most #{most} characters"
            %{"kind" => kind} -> kind
          end

        "`#{i["name"]}` (#{kind}#{if i["required"] == false, do: ", may be left out"}): #{i["about"]}"
      end)

    "\"#{name}\"#{if action["called"], do: " (as #{action["called"]})"}: #{about}#{if given != "", do: " Inputs: #{given}."}#{if action["waits"], do: " It then waits for the yes of a person."}"
  end

  @doc false
  # inside `DB.as/2`: what waits for a yes about this thing, and what was refused, of each the newest ten
  def asked_of(thing) do
    DB.all(
      """
      select action, inputs, state from (select a.*, row_number() over (partition by a.state order by a.at desc) as n
        from graphboard.act a where a.node = $1::text::uuid and a.state in ('proposed', 'dismissed')) a
       where n <= 10 order by state desc, at desc
      """,
      [thing]
    )
  end

  @doc "What waits or was refused, as one line for a model."
  def asked_in_words(%{"action" => name, "inputs" => inputs, "state" => state}) do
    given = Enum.map_join(Enum.sort(inputs), "; ", fn {k, v} -> "#{k}: #{v}" end)

    "#{if state == "proposed", do: "proposed already, and waits for a yes", else: "proposed before, and refused"}: \"#{name}\"#{if given != "", do: ", #{given}"}"
  end

  @doc "Whether anything at all may be done on a board that this one may read."
  def any?(by) do
    match?(
      {:ok, %{"any" => true}},
      DB.as(by, fn -> DB.one("select exists (select from graphboard.board_action) as any") end)
    )
  end

  @doc """
  Does an action on a board (its id, or nil for that of a thing that is given by its id): `%{"action" => name, "thing" => id or [type, key], "inputs" => %{...}}`. Answers with the act: its `id`, and its `state`,
  `done` or `proposed`. With `"propose" => true` it waits for a yes also when it need not. All or nothing.
  """
  def act(by, board, %{"action" => name, "thing" => thing} = spec) do
    board = board || (Graph.uuid?(thing) && board_of(by, thing))

    fn ->
      with true <- is_binary(board) || {:error, :not_found},
           {:ok, action} <- action(name),
           {:ok, target, lasting} <- things(board, action, thing),
           {:ok, inputs} <- inputs(action, spec["inputs"] || %{}),
           :ok <- new(action, {inputs, target, lasting}) do
        DB.one(
          "select id, state, name, inputs from graphboard.act_new($1::text::uuid, $2, $3::text::uuid, $4, $5, $6, $7)",
          [board, name, lasting["id"], [target["type"], target["key"]], target["name"], inputs, spec["propose"] == true]
        )
        |> carry_out(board, action, target, lasting)
      end
    end
    |> then(&DB.as(by, &1))
    |> told_of(board)
  end

  def act(_, _, _), do: {:error, "an act has an `action`, a `thing` and its `inputs`"}

  @doc """
  Says yes or no to what is proposed (the id of the act). With a yes, `"inputs"` are those that are to be another; what was proposed is kept beside them.
  `"why"` says the reason. When the thing is no longer as it was, such as an invoice that has been paid since, a yes is refused, and no is the answer.
  """
  def decide(by, id, yes, more \\ %{}) when is_boolean(yes) do
    asked = "select id, board, action, node, target, name, inputs, state from graphboard.act where id = $1::text::uuid"

    case DB.as(by, fn -> DB.one(asked, [id]) end) do
      {:ok, nil} -> {:error, :not_found}
      {:ok, a} -> fn -> decided(a, yes, more) end |> then(&DB.as(by, &1)) |> told_of(a["board"])
      error -> error
    end
  end

  @decide "select id, state, name, inputs from graphboard.act_decide($1::text::uuid, $2, $3, $4)"

  defp decided(a, false, more),
    do: DB.one(@decide, [a["id"], false, nil, more["why"]]) || {:error, :not_found}

  defp decided(a, true, more) do
    board = a["board"]

    with true <- a["state"] == "proposed" || {:error, "that is #{a["state"]} already"},
         {:ok, action} <- action(a["action"]),
         {:ok, target, lasting} <- things(board, action, a["target"]),
         {:ok, inputs} <- inputs(action, Map.merge(a["inputs"], more["inputs"] || %{})) do
      case DB.one(@decide, [a["id"], true, inputs, more["why"]]) do
        nil -> {:error, :not_found}
        act -> carry_out(act, board, action, target, lasting)
      end
    end
  end

  @doc "What was done, dismissed or is proposed (`state`, or all) on a board (its id), or on all that this one may read; the newest first, at most 200."
  def acts(by, board \\ nil, state \\ nil) do
    DB.as(by, fn ->
      DB.all(
        """
        select a.id, d.name as board, a.action, a.node as thing, a.target, a.name, a.inputs, a.proposed, a.state, a.at, a.decided_at, a.why,
               p.name as by, q.name as decided_by
          from graphboard.act a join graphboard.board d on d.id = a.board left join graphboard.principal p on p.id = a.by
          left join graphboard.principal q on q.id = a.decided_by
         where ($1::text is null or a.board = $1::text::uuid) and ($2::text is null or a.state = $2) order by a.at desc limit 200
        """,
        [board, state]
      )
    end)
  end

  @doc "The process that calls this gets `{Graphboard.Action, board}` each time something was proposed or decided on any board."
  def subscribe, do: Phoenix.PubSub.subscribe(Graphboard.PubSub, "acts")

  defp board_of(by, thing) do
    sql = "select board from graphboard.node where id = $1::text::uuid"
    with {:ok, %{"board" => board}} <- DB.as(by, fn -> DB.one(sql, [thing]) end), do: board, else: (_ -> nil)
  end

  defp told_of({:ok, _} = done, board) do
    Phoenix.PubSub.broadcast(Graphboard.PubSub, "acts", {__MODULE__, board})
    done
  end

  defp told_of(error, _), do: error

  ## What it is done to

  defp action(name) do
    case DB.one("select name, type, fits, unless, inputs, does, many from graphboard.action where name = $1", [name]) do
      nil -> {:error, "there is no action called #{name}"}
      action -> {:ok, action}
    end
  end

  # what a thing says of itself now, as an expectation reads it
  defp told do
    """
    select graphboard.told(n.props, (select jsonb_object_agg(s.property, s.value) from (
      select distinct on (v.property) v.property, v.value from graphboard.observation v where v.node = n.id and v.board = n.board
       order by v.property, v.at desc, v.id desc) s)) as told
    """
  end

  # the thing, and the one that lasts: a Discrepancy is gone as soon as it is put right, so what is done is of what it is about
  defp things(board, action, thing) do
    target = Graph.ids(board, [thing])[thing] |> thing(board) |> meant(action, board)

    lasting =
      if is_map(target) && target["type"] == "Discrepancy",
        do:
          DB.one(
            "select target from graphboard.edge where source = $1::text::uuid and relation = 'about' and board = $2::text::uuid and status <> 'retired'",
            [target["id"], board]
          )["target"]
          |> thing(board),
        else: target

    cond do
      match?({:several, _}, target) ->
        {:error,
         "that may be meant of more than one: #{target |> elem(1) |> Enum.map_join("; ", &"#{&1["name"]} (#{&1["id"]})")}. Give the id of one"}

      target == nil or lasting == nil ->
        {:error, "the thing is not there, or no longer"}

      # its Discrepancy goes a second after it was put right
      target["type"] == "Discrepancy" and not Expectation.amiss?(board, target["told"]["expectation"], lasting) ->
        {:error, "that is as expected by now"}

      not DB.one("select graphboard.is_kind($1, $2) as fits", [target["type"], action["type"]])["fits"] ->
        {:error, "#{action["name"]} is for a #{action["type"]}, and that is a #{target["type"]}"}

      not DB.one("select graphboard.has_all($1, $2) and not graphboard.has_one($1, $3) as fits", [
        target["told"],
        action["fits"],
        action["unless"]
      ])["fits"] ->
        {:error, "#{action["name"]} does not fit this thing as it is now"}

      true ->
        {:ok, target, lasting}
    end
  end

  # an invoice is named, and what is meant is that it is late
  defp meant(nil, _, _), do: nil

  defp meant(target, action, board) do
    found =
      DB.all(
        """
        select d.id, d.name from graphboard.edge e join graphboard.node d on d.id = e.source and d.board = e.board
         where e.target = $1::text::uuid and e.board = $2::text::uuid and e.relation = 'about' and e.status <> 'retired' and d.type = 'Discrepancy' and d.status <> 'retired'
           and graphboard.is_kind(d.type, $3) and not graphboard.is_kind($4, $3) order by d.name limit 10
        """,
        [target["id"], board, action["type"], target["type"]]
      )

    case found do
      [] -> target
      [one] -> thing(one["id"], board)
      several -> {:several, several}
    end
  end

  defp thing(nil, _), do: nil

  defp thing(id, board) do
    DB.one(
      "select n.id, n.type, n.key, n.name, t.told from graphboard.node n, lateral (#{told()}) t where n.id = $1::text::uuid and n.board = $2::text::uuid and n.status <> 'retired'",
      [id, board]
    )
  end

  ## What it is given

  defp inputs(action, given) when is_map(given) do
    given = Map.reject(given, fn {_, v} -> v == nil or (is_binary(v) and String.trim(v) == "") end)
    names = Enum.map(action["inputs"], & &1["name"])

    wrong =
      for name <- Map.keys(given) -- names do
        "it takes no #{name}"
      end ++
        for %{"name" => name} = i <- action["inputs"], why = wrong(i, given[name]) do
          "#{name} #{why}"
        end

    if wrong == [], do: {:ok, given}, else: {:error, "#{action["name"]}: #{Enum.join(wrong, "; ")}"}
  end

  defp inputs(_, _), do: {:error, "the inputs are names with their values"}

  defp wrong(i, nil), do: if(i["required"] != false, do: "is missing (#{i["about"]})")

  defp wrong(%{"kind" => "text"} = i, v) do
    most = i["most"] || @most_text
    if not (is_binary(v) and String.length(v) <= most), do: "is a text of at most #{most} characters"
  end

  defp wrong(%{"kind" => "number"}, v), do: if(not is_number(v), do: "is a number")
  defp wrong(%{"kind" => "choice", "choices" => c}, v), do: if(v not in c, do: "is one of #{Enum.join(c, ", ")}")

  defp wrong(%{"kind" => "day"} = i, v) do
    case is_binary(v) && Date.from_iso8601(v) do
      {:ok, day} ->
        if i["least"] == "today" and Date.compare(day, Graphboard.Expectation.today_here()) == :lt,
          do: "is over already"

      _ ->
        "is a day such as 2026-12-31"
    end
  end

  # one that may be done many times is not done for what is so already: a model would note the same thing each time it hears it
  defp new(%{"many" => true, "does" => [_ | _] = does}, {_, target, lasting} = from) do
    so? =
      Enum.all?(does, fn e ->
        with %{"set" => property, "to" => value} <- e,
             {:ok, property} <- filled(property, from),
             {:ok, value} <- filled(value, from) do
          own(if(e["on"] == "about", do: lasting, else: target), property) == value
        else
          _ -> false
        end
      end)

    if so?, do: {:error, "that is so already"}, else: :ok
  end

  defp new(_, _), do: :ok

  ## What it does

  defp carry_out(%{"state" => "done"} = act, board, action, target, lasting) do
    from = {act["inputs"], target, lasting}

    with :ok <- all(action["does"], &effect(board, &1, from)) do
      noted(act, board, action, lasting)
      act
    end
  end

  defp carry_out(act, _, _, _, _), do: act

  defp all(list, fun) do
    Enum.reduce_while(list, :ok, fn x, _ -> with(:ok <- fun.(x), do: {:cont, :ok}, else: (e -> {:halt, e})) end)
  end

  defp effect(board, %{"set" => property, "to" => value} = e, {_, target, lasting} = from) do
    on = if e["on"] == "about", do: lasting, else: target

    with {:ok, property} <- filled(property, from),
         {:ok, value} <- filled(value, from),
         %{} <- World.told(board, [%{"thing" => on["id"], "property" => property, "value" => value, "acted" => true}]),
         do: :ok
  end

  defp effect(board, %{"add" => what}, from) do
    with {:ok, what} <- filled(what, from) do
      case Graph.put(board, Map.put(what, "origin", "action")) do
        %{"missing" => []} ->
          :ok

        %{"missing" => missing} ->
          {:error, "not there: #{Enum.map_join(missing, ", ", &(&1 |> List.wrap() |> Enum.join("/")))}"}
      end
    end
  end

  # each `{...}` once: what comes in its place is not looked through again
  defp filled(what, from) do
    {:ok, fill(what, from)}
  catch
    {:nothing, name} -> {:error, "there is no #{name} to put into what this does"}
  end

  defp fill(text, from) when is_binary(text),
    do: Regex.replace(~r/\{([^{}]+)\}/, text, fn _, name -> name |> value(from) |> plain(name) end)

  defp fill(list, from) when is_list(list), do: Enum.map(list, &fill(&1, from))
  defp fill(map, from) when is_map(map), do: Map.new(map, fn {k, v} -> {k, fill(v, from)} end)
  defp fill(other, _), do: other

  defp value("thing." <> name, {_, target, _}), do: own(target, name)
  defp value("about." <> name, {_, _, lasting}), do: own(lasting, name)
  defp value(name, {inputs, _, _}), do: inputs[name] || ""

  defp own(thing, name) when name in ~w(id type key name), do: thing[name]
  defp own(thing, name), do: thing["told"][name]

  defp plain(v, _) when is_binary(v), do: v
  defp plain(v, _) when is_number(v) or is_boolean(v), do: to_string(v)
  defp plain(_, name), do: throw({:nothing, name})

  # what was done is part of what is known of the thing; `graphboard.act` is what counts
  defp noted(act, board, action, lasting) do
    key = "act: #{act["id"]}"
    who = DB.one("select name from graphboard.principal where id = graphboard.me()")["name"]

    props =
      Map.merge(act["inputs"], %{"by" => who, "date" => Graphboard.Expectation.today_here(), "action" => action["name"]})

    Graph.put(board, %{
      "origin" => "action",
      "nodes" => [
        %{
          "type" => "Action",
          "key" => key,
          "name" => String.slice("#{action["name"]}: #{lasting["name"]}", 0, 200),
          "props" => props
        }
      ],
      "edges" => [%{"source" => ["Action", key], "relation" => "about", "target" => lasting["id"]}]
    })
  end
end

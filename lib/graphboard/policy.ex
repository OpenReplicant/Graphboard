defmodule Graphboard.Policy do
  @moduledoc """
  What is to be told when something happens: a step (`Graphboard.Step`) that needs no program.

      %{"on" => [%{"all" => [%{"field" => "data.type", "eq" => "Invoice"}, %{"field" => "data.props.status", "eq" => "late"},
                             %{"not" => %{"field" => "old.props.status", "eq" => "late"}}]}],
        "where" => [%{"as" => "customer", "of" => "thing", "link" => "billed_to", "type" => "Customer"},
                    %{"as" => "complaint", "of" => "customer", "link" => "raised_by", "way" => "in",
                      "when" => %{"field" => "props.status", "eq" => "open"}}],
        "give" => %{"type" => "invoice.late", "data" => %{"text" => "{thing.name} is late, and {customer.name} has complained: {complaint.name}"}}}

  - `on`: conditions (`Graphboard.Condition`) over the change alone, one of which must be met. Nothing is read from the graph for the others. A change has `op`,
    `what`, `data` (as it is now), `old` (all of it as it was before, when it was `changed`), and for a link its two ends, `source` and `target`, each with
    `type`, `key`, `name` and `props`.
  - `where`, if need be: what must be so around it now, in order. Each goes from the things called `of` along a `link`, its `way` `out` (as when it is not
    said) or `in`, to those of a `type` for which `when` holds, and calls them `as`. There has to be one, or with `"none" => true` there must be none.
    The first things are `thing`, which is what was changed (of a link its source, of a document what it is about), and for a link `source` and `target`.
  - `give`: the `type` of the message and its `data`, in which `{customer.name}` is what a thing says of itself (`id`, `type`, `key`, `name`, or a property),
    `{old.status}` what the changed thing said before. Several things are given with commas between, ten at most; what is not there is given as nothing.

  **Where it goes** is what the step `runs`: a URL is sent it by POST, as a CloudEvent in JSON; with `board` it becomes a `Message` on the board,
  `about` the thing, which is a change that others follow, such as an agent's session. What is in it was written by whoever may write to the
  graph: it is something to read, not something to obey.

  It looks only at what happens after it was made. The same message may come twice after a crash, with the same `id`. When the things around are what
  changes last, `on` has to be about them: a complaint that comes after the invoice was late needs a policy that begins at the complaint.
  """
  alias Graphboard.{Condition, DB}

  @given ~w(id type key name)
  # the most things that one part of `where` finds, and that a text names
  @found 200
  @named 10
  # what `try/3` looks at, and tells
  @tried 500
  @shown 20

  @doc "`nil`, or what is wrong with it."
  def wrong(%{"on" => on, "give" => give} = policy) do
    where = policy["where"] || []

    cond do
      Map.keys(policy) -- ~w(on where give) != [] ->
        "a policy has only on, where and give"

      not (is_list(on) and on != [] and Enum.all?(on, &Condition.valid?/1)) ->
        "`on` is a list of conditions, at least one"

      not (is_list(where) and length(where) <= 10 and Enum.all?(where, &part?/1)) ->
        "each of `where` has `as`, `of` and a `link`, and if need be `way` (out, in), `type`, `when` and `none`; ten at most"

      why = unknown(where) ->
        why

      not (is_map(give) and Map.keys(give) -- ~w(type data) == [] and text?(give["type"]) and is_map(give["data"])) ->
        "`give` has a `type` and its `data`"

      true ->
        nil
    end
  end

  def wrong(_), do: "a policy has `on` and `give`, and if need be `where`"

  defp part?(%{"as" => as, "of" => of, "link" => link} = p) do
    Map.keys(p) -- ~w(as of link way type when none) == [] and is_binary(as) and as =~ ~r/\A[a-z][a-z0-9_]{0,29}\z/ and
      as not in ~w(thing source target old) and is_binary(of) and text?(link) and p["way"] in [nil, "in", "out"] and
      (p["type"] == nil or text?(p["type"])) and (p["when"] == nil or Condition.valid?(p["when"])) and
      p["none"] in [nil, true, false]
  end

  defp part?(_), do: false

  # each begins at something that an earlier one found
  defp unknown(where) do
    Enum.reduce_while(where, ~w(thing source target), fn p, known ->
      cond do
        p["of"] not in known -> {:halt, "nothing before it in `where` is called #{p["of"]}"}
        p["as"] in known -> {:halt, "two in `where` are called #{p["as"]}"}
        p["none"] -> {:cont, known}
        true -> {:cont, [p["as"] | known]}
      end
    end)
    |> then(&if(is_binary(&1), do: &1))
  end

  defp text?(t), do: is_binary(t) and String.trim(t) != "" and String.length(t) <= 200

  @doc "Those of the changes that `on` is about, each with what it was and its ends. Inside `DB.as/2`."
  def met(changes, policy), do: changes |> whole() |> Enum.filter(&on?(&1, policy))

  defp on?(change, policy), do: Enum.any?(policy["on"], &Condition.met?(change, &1))

  defp whole(changes) do
    ends = for %{"what" => "edge", "data" => d} <- changes, id <- [d["source"], d["target"]], id, uniq: true, do: id
    things = things(ends)

    for c <- changes do
      c = if c["op"] == "changed", do: Map.put(c, "old", Map.merge(c["data"], c["was"] || %{})), else: c

      if c["what"] == "edge",
        do: for(e <- ~w(source target), n = things[c["data"][e]], into: c, do: {e, n}),
        else: c
    end
  end

  defp things([]), do: %{}

  defp things(ids),
    do:
      "select id, type, key, name, props from graphboard.node where id = any($1::text[]::uuid[])"
      |> DB.all([ids])
      |> Map.new(&{&1["id"], &1})

  @doc "What is to be told of these changes, of which `on` was met: a CloudEvent for each around which `where` holds. Inside `DB.as/2`; `step` has the `name`, the `board` and the `board_name`."
  def messages(changes, policy, step) do
    for c <- changes, found = found(c, policy["where"] || [], step["board"]) do
      %{
        "specversion" => "1.0",
        "id" => "#{step["name"]}-#{c["seq"]}",
        "source" => "graphboard/" <> URI.encode(step["board_name"], &URI.char_unreserved?/1),
        "type" => policy["give"]["type"],
        "time" => DateTime.to_iso8601(c["at"]),
        "subject" => subject(found, c),
        "data" => fill(policy["give"]["data"], found)
      }
    end
  end

  defp subject(%{"thing" => [%{"id" => id} | _]}, _) when is_binary(id), do: id
  defp subject(_, c), do: c["id"]

  defp found(c, where, board) do
    Enum.reduce_while(where, first(c), fn p, found ->
      things = around(found[p["of"]] || [], p, board)

      case {things, p["none"] == true} do
        {[], true} -> {:cont, found}
        {[_ | _], false} -> {:cont, Map.put(found, p["as"], things)}
        _ -> {:halt, nil}
      end
    end)
  end

  defp first(%{"what" => "node"} = c),
    do: %{"thing" => [thing(c, "data")], "old" => if(c["old"], do: [thing(c, "old")], else: [])}

  defp first(%{"what" => "edge"} = c) do
    source = List.wrap(c["source"])
    %{"thing" => source, "source" => source, "target" => List.wrap(c["target"]), "old" => []}
  end

  defp first(%{"data" => d}),
    do: %{"thing" => [d["about"]] |> Enum.reject(&is_nil/1) |> things() |> Map.values(), "old" => []}

  defp thing(c, which), do: c[which] |> Map.take(~w(type key name props)) |> Map.put("id", c["id"])

  defp around([], _, _), do: []

  defp around(from, p, board) do
    {here, there} = if p["way"] == "in", do: {"target", "source"}, else: {"source", "target"}

    # `here` and `there` are one of two words, never what was given
    """
    select distinct n.id, n.type, n.key, n.name, n.props from graphboard.edge e join graphboard.node n on n.id = e.#{there}
     where e.#{here} = any($1::text[]::uuid[]) and e.relation = $2 and e.board = $3::text::uuid and n.board = e.board
       and e.status <> 'retired' and n.status <> 'retired' and ($4::text is null or n.type = $4)
       and (e.valid_from is null or e.valid_from <= now()) and (e.valid_to is null or e.valid_to > now()) order by n.name, n.id
    """
    |> DB.all([from |> Enum.map(& &1["id"]) |> Enum.reject(&is_nil/1), p["link"], board, p["type"]])
    |> Stream.filter(&(p["when"] == nil or Condition.met?(&1, p["when"])))
    |> Enum.take(@found)
  end

  # each `{...}` once: what comes in its place is not looked through again
  defp fill(text, found) when is_binary(text),
    do: Regex.replace(~r/\{([a-z0-9_]+)\.([^{}]+)\}/, text, fn _, who, what -> said(found[who] || [], what) end)

  defp fill(list, found) when is_list(list), do: Enum.map(list, &fill(&1, found))
  defp fill(map, found) when is_map(map), do: Map.new(map, fn {k, v} -> {k, fill(v, found)} end)
  defp fill(other, _), do: other

  defp said(things, what) do
    things
    |> Enum.map(&if(what in @given, do: &1[what], else: (&1["props"] || %{})[what]))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq()
    |> Enum.take(@named)
    |> Enum.map_join(", ", &if(is_binary(&1), do: &1, else: JSON.encode!(&1)))
  end

  @doc "What it would have told of the last #{@tried} changes of a board (its id), by what is there now: `looked_at`, `met` (by `on` alone), and the first `messages`. Nothing is sent."
  def try(by, board, policy) do
    with nil <- wrong(policy) do
      DB.as(by, fn ->
        case DB.one("select name from graphboard.board where id = $1::text::uuid", [board]) do
          nil ->
            {:error, :not_found}

          %{"name" => name} ->
            changes =
              "select seq, at, board, op, what, id, by, data, was from graphboard.change where board = $1::text::uuid order by tx desc, seq desc limit #{@tried}"
              |> DB.all([board])

            met = met(changes, policy)

            messages =
              met |> Enum.take(@tried) |> messages(policy, %{"name" => "try", "board" => board, "board_name" => name})

            %{
              "looked_at" => length(changes),
              "met" => length(met),
              "told" => length(messages),
              "messages" => Enum.take(messages, @shown)
            }
        end
      end)
    else
      why -> {:error, why}
    end
  end

  @doc "Handles changes for a step that has a policy: `Graphboard.Step`'s `run/2`."
  def run(changes, step) do
    with {:ok, messages} <- DB.as(step["principal"], fn -> messages(changes, step["policy"], step) end) do
      if step["runs"] == "board", do: on_board(messages, changes, step), else: sent(messages, step)
    end
  end

  defp sent(messages, step) do
    with {:ok, key} <- Graphboard.Step.Remote.key(step["key_from"]) do
      Enum.reduce_while(messages, :ok, fn message, :ok ->
        case Graphboard.HTTP.post(step["runs"], message,
               key: key,
               timeout: 30_000,
               type: "application/cloudevents+json"
             ) do
          {:ok, _} -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp on_board([], _, _), do: :ok

  defp on_board(messages, changes, _step) do
    # what was removed has nothing to be linked to
    there = for c <- changes, c["op"] != "removed" or c["what"] != "node", into: MapSet.new(), do: c["seq"]

    nodes =
      for m <- messages do
        text = if is_binary(m["data"]["text"]), do: m["data"]["text"], else: m["type"]

        props =
          for {k, v} <- m["data"],
              into: %{"message_type" => m["type"]},
              do: {k, if(is_binary(v), do: v, else: JSON.encode!(v))}

        %{
          "type" => "Message",
          "key" => m["id"],
          "name" => String.slice(text, 0, 200),
          "props" => props,
          "status" => "confirmed"
        }
      end

    edges =
      for m <- messages,
          MapSet.member?(there, m["id"] |> String.split("-") |> List.last() |> String.to_integer()),
          Graphboard.Graph.uuid?(m["subject"]),
          do: %{
            "source" => ["Message", m["id"]],
            "relation" => "about",
            "target" => m["subject"],
            "status" => "confirmed"
          }

    {:add, %{"nodes" => nodes, "edges" => edges}}
  end
end

defmodule Graphboard.Web.MCP.Resources do
  @moduledoc """
  What an agent can read and watch over MCP, beside the tools (`Graphboard.Web.MCP.Tools`): a board, a thing and the kinds as resources,
  and one event, that a board changed. As the one who asks.
  """
  alias Graphboard.{Access, Changes, DB, Graph, Vocabulary}
  alias Graphboard.Web.MCP.Tools

  @doc "The kinds, and the boards that `me` may read. A thing is read by its id, through the template."
  def resources(me) do
    [
      %{
        "uri" => "graphboard://kinds",
        "name" => "kinds",
        "title" => "Kinds of things and links",
        "description" => "What each kind means, for `remember`",
        "mimeType" => "text/markdown"
      }
      | for b <- Access.boards(me) do
          %{
            "uri" => "graphboard://board/" <> encoded(b),
            "name" => b["name"],
            "title" => "Board: #{b["name"]}",
            "description" => if(b["about"] == "", do: "#{b["nodes"]} things", else: b["about"]),
            "mimeType" => "text/markdown"
          }
        end
    ]
  end

  def templates do
    [
      %{
        "uriTemplate" => "graphboard://thing/{id}",
        "name" => "thing",
        "title" => "A thing",
        "description" => "What is known of it",
        "mimeType" => "text/markdown"
      },
      %{
        "uriTemplate" => "graphboard://board/{name}",
        "name" => "board",
        "title" => "A board",
        "description" => "What it is for, and what is most linked on it",
        "mimeType" => "text/markdown"
      }
    ]
  end

  @doc "A resource as text, or `:error` when there is none that `me` can see."
  def read(me, uri) do
    case target(me, uri) do
      :kinds ->
        {things, links} = kinds(me)

        {:ok,
         "Kinds of things:\n#{Enum.map_join(things, "\n", &term/1)}\n\nKinds of links:\n#{Enum.map_join(links, "\n", &term/1)}"}

      {:board, b} ->
        {:ok, %{"nodes" => nodes}} = Graph.picture(me, boards: [b["name"]], limit: 30)

        lines =
          for n <- nodes,
              do: Graph.line("- #{n["name"]}#{titled(n["title"])} (#{n["type"]}, #{n["links"]} links, id #{n["id"]})")

        about = if b["about"] == "", do: "", else: b["about"] <> "\n"

        {:ok,
         "# #{b["name"]}\n#{about}#{b["nodes"]} things. It is #{b["owner"]}'s, its visibility is #{b["visibility"]}, and you may #{if b["write"], do: "read and write", else: "read"} it.\n\nMost linked:\n#{Enum.join(lines, "\n")}"}

      {:thing, id} ->
        {:ok, %{"text" => text}} = Graph.view(me, "about", %{"ids" => [id], "max" => 6_000})
        {:ok, text}

      nil ->
        :error
    end
  end

  defp target(_, "graphboard://kinds"), do: :kinds

  defp target(me, "graphboard://board/" <> name) do
    board = Enum.find(Access.boards(me), &(name in [&1["name"], encoded(&1)]))
    if board, do: {:board, board}
  end

  defp target(me, "graphboard://thing/" <> id) do
    with {:ok, %{"nodes" => [thing]}} <- Graph.neighbours(me, [id], hops: 0),
         do: {:thing, thing["id"]},
         else: (_ -> nil)
  end

  defp target(_, _), do: nil
  defp encoded(board), do: URI.encode(board["name"], &URI.char_unreserved?/1)

  @doc "The ids of the boards on which something may happen that changes this resource; none if it never changes or cannot be seen."
  def boards_of(me, uri) do
    case target(me, uri) do
      {:board, b} -> [b["id"]]
      # a link to it, or a document about it, may be on any
      {:thing, _} -> Enum.map(Access.boards(me), & &1["id"])
      _ -> []
    end
  end

  @doc "Whether this change, on one of its boards, changes what the resource says."
  def touches?("graphboard://thing/" <> id, change),
    do:
      String.downcase(id) in [change["id"], change["data"]["source"], change["data"]["target"], change["data"]["about"]]

  def touches?(_, _), do: true

  ## Events

  @doc "The one kind of event: something was written to a board, in one go."
  def event do
    line = %{
      "type" => "object",
      "properties" => %{
        "op" => %{"type" => "string"},
        "what" => %{"type" => "string"},
        "id" => %{"type" => "string"},
        "said" => %{"type" => "string"}
      }
    }

    %{
      "name" => "board.changed",
      "title" => "A board changed",
      "description" =>
        "Somebody added, changed or removed things, links or documents on a board. One event for all that was written together, with the first 20 changes in words; the tool `changes` has the rest",
      "delivery" => ["push", "poll"],
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{
          "board" => %{"type" => "string", "description" => "The name of the board"},
          "mine" => %{
            "type" => "boolean",
            "default" => false,
            "description" => "Also what was written with the same key as yours"
          }
        },
        "required" => ["board"],
        "additionalProperties" => false
      },
      "payloadSchema" => %{
        "type" => "object",
        "properties" => %{
          "board" => %{"type" => "string"},
          "by" => %{"type" => "string", "description" => "Who wrote it"},
          "changes" => %{"type" => "array", "items" => line},
          "more" => %{"type" => "integer", "description" => "How many changes are left out"}
        },
        "required" => ["board", "by", "changes", "more"]
      }
    }
  end

  @doc "The board that an event is asked for, if `me` can see it."
  def event_board(me, args) do
    with :ok <- Tools.fits(event()["inputSchema"], args || %{}, "the arguments") do
      case Enum.find(Access.boards(me), &(&1["name"] == args["board"])) do
        nil -> {:forbidden, "there is no board of that name that you can see"}
        board -> {:ok, board}
      end
    end
  end

  @doc "The events after `cursor`: `{:ok, events, cursor, more?}`."
  def events(me, board, args, cursor, most) do
    most = if is_integer(most) and most > 0, do: min(most, 100), else: 50

    with {:ok, %{"changes" => page, "cursor" => next}} <- Changes.since(me, cursor, 1_000) do
      events = occurrences(me, board, args, Enum.filter(page, &(&1["board"] == board["id"])))

      if length(events) > most do
        events = Enum.take(events, most)
        {:ok, events, List.last(events)["cursor"], true}
      else
        {:ok, events, next, length(page) == 1_000}
      end
    end
  end

  @doc "Changes of one board as events, one for each time that something was written. What `me` wrote is left out, so that an agent does not wake itself."
  def occurrences(me, board, args, changes) do
    changes
    |> Enum.reject(&(&1["by"] == me and args["mine"] != true))
    # the first part of a cursor is the transaction
    |> Enum.chunk_by(&hd(String.split(&1["cursor"], "-")))
    |> Enum.map(fn together ->
      first = told(me, Enum.take(together, 20))
      last = List.last(together)

      %{
        "eventId" => last["cursor"],
        "name" => event()["name"],
        "timestamp" => DateTime.to_iso8601(last["at"]),
        "cursor" => last["cursor"],
        "data" => %{
          "board" => board["name"],
          "by" => hd(first)["by"],
          "changes" => Enum.map(first, &Map.take(&1, ["op", "what", "id", "said"])),
          "more" => length(together) - length(first)
        }
      }
    end)
  end

  ## In words, for these and for the tools

  @doc false
  # each change in words, with names in the place of ids
  def told(me, changes) do
    ids = for c <- changes, id <- [c["id"], c["data"]["source"], c["data"]["target"]], id, uniq: true, do: id
    who = for c <- changes, c["by"], uniq: true, do: c["by"]

    {:ok, {things, people, boards}} =
      DB.as(me, fn ->
        named = fn sql, ids -> sql |> DB.all([ids]) |> Map.new(&{&1["id"], &1["name"]}) end

        {named.("select id, name from graphboard.node where id = any($1::text[]::uuid[])", ids),
         named.("select id, name from graphboard.principal where id = any($1::text[]::uuid[])", who),
         named.(
           "select id, name from graphboard.board where id = any($1::text[]::uuid[])",
           Enum.map(changes, & &1["board"])
         )}
      end)

    for c <- changes do
      d = c["data"]

      said =
        case c["what"] do
          # of what was removed the log keeps only the kind
          "node" when not is_map_key(d, "key") ->
            "a #{d["type"]}"

          "edge" when not is_map_key(d, "source") ->
            "a link: #{words(d["relation"] || "")}"

          "document" when not is_map_key(d, "uri") ->
            "a document"

          "node" ->
            "#{d["type"]}/#{d["key"]}#{if d["name"] != d["key"], do: " \"#{d["name"]}\""}#{unsure(d)}"

          "edge" ->
            "link: #{things[d["source"]] || "something"} #{words(d["relation"])} #{things[d["target"]] || "something"}#{unsure(d)}"

          "document" ->
            "document \"#{d["title"]}\" (#{d["uri"]})"

          other ->
            "#{other} #{c["id"]}"
        end

      %{
        "at" => c["at"],
        "by" => people[c["by"]] || "somebody",
        "op" => c["op"],
        "said" => Graph.line(said),
        "board" => boards[c["board"]],
        "id" => c["id"],
        "what" => c["what"]
      }
    end
  end

  @doc false
  # The kinds of things and of links that `me` is told. Of those of published ontologies, only what a board that `me` may read can use;
  # nor is another of them named as what a link joins.
  def kinds(me) do
    {:ok, terms} = Graph.terms(me)
    {:ok, usable} = Vocabulary.usable(me)
    {hidden, shown} = Enum.split_with(terms, &(&1["taken"] and &1["vocabulary"] not in usable))
    hidden = MapSet.new(hidden, & &1["name"])

    shown
    |> Enum.map(fn t ->
      Map.update!(t, "ends", &Enum.reject(&1, fn pair -> Enum.any?(pair, fn kind -> kind in hidden end) end))
    end)
    |> Enum.split_with(&(&1["kind"] == "thing"))
  end

  def term(t) do
    joins =
      case for([a, b] <- t["ends"], do: "from #{a || "anything"} to #{b || "anything"}") do
        [] -> ""
        pairs -> " (#{Enum.join(pairs, ", or ")})"
      end

    # a published description may be long
    about = if t["taken"], do: String.slice(t["about"], 0, 200), else: t["about"]
    "- #{t["name"]}#{joins}: #{about}"
  end

  def titled(title), do: if(is_binary(title), do: ": " <> String.slice(title, 0, 90), else: "")
  def words(relation), do: String.replace(relation, "_", " ")
  def unsure(%{"status" => "provisional"}), do: " (provisional)"
  def unsure(_), do: ""
end

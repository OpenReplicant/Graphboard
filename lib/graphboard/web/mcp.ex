defmodule Graphboard.Web.MCP do
  @moduledoc """
  The graph for an agent, over the Model Context Protocol (https://modelcontextprotocol.io), at `/mcp`. This module is the protocol;
  what is offered is in `Graphboard.Web.MCP.Tools` and `Graphboard.Web.MCP.Resources`. `docs/mcp.md` says how to connect.

  Two revisions are spoken, told apart by each request, and nothing is kept between requests:

  - `2026-07-28`: a request carries its version in its `_meta` and its headers. `subscriptions/listen` and the Events extension
    (`io.modelcontextprotocol/events`, a beta) tell what changed, on a stream that stays open.
  - `2025-11-25` and `2025-06-18`, for clients that begin with `initialize`: the same tools and resources, without a session and without
    word of changes.

  Whoever calls gives their key as a bearer token, as for `/api`; a browser's session does not count here.
  """
  import Plug.Conn
  alias Graphboard.{Access, Changes}
  alias Graphboard.Web.MCP.{Resources, Tools}

  @behaviour Plug
  @modern "2026-07-28"
  @legacy ["2025-11-25", "2025-06-18"]
  @meta "io.modelcontextprotocol/"
  @events "io.modelcontextprotocol/events"

  # what says nothing for this long is taken for dead by what is between
  @quiet 15_000
  @shortest 1_000

  @parse_error -32_700
  @invalid_request -32_600
  @no_method -32_601
  @invalid_params -32_602
  @header_mismatch -32_020
  @unsupported_version -32_022
  @event_not_found -32_023
  @event_forbidden -32_024

  @parsers Plug.Parsers.init(parsers: [:json], pass: ["*/*"], json_decoder: JSON, length: 20_000_000)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{path_info: [_ | _]} = conn, _), do: conn |> send_resp(404, "not there") |> halt()

  def call(conn, _) do
    # what is sent is read when it is known who sends it
    with :ok <- origin(conn), {:ok, me, key} <- who(conn), :ok <- posted(conn), conn = parsed(conn) do
      request(conn, conn.body_params, %{id: me, holds?: fn -> Access.whose(key) == me end})
    else
      {status, headers, message} ->
        headers
        |> Enum.reduce(conn, fn {k, v}, c -> put_resp_header(c, k, v) end)
        |> json(status, %{"jsonrpc" => "2.0", "error" => %{"code" => @invalid_request, "message" => message}})
    end
  end

  # A page of another site may have had its name point to this machine, so that its own name is also the host asked for. Programs send no
  # origin; so only a page that is on this very port of this machine is let through.
  defp origin(conn) do
    own? =
      Enum.all?(get_req_header(conn, "origin"), fn origin ->
        match?(%{host: h, port: p} when h in ["127.0.0.1", "localhost", "::1"] and p == conn.port, URI.parse(origin))
      end)

    if own?, do: :ok, else: {403, [], "not from this origin"}
  end

  defp who(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] ->
        if id = Access.whose(key),
          do: {:ok, id, key},
          else:
            {401, [{"www-authenticate", ~s(Bearer realm="graphboard", error="invalid_token")}], "nobody has this key"}

      _ ->
        {401, [{"www-authenticate", ~s(Bearer realm="graphboard")}], "a key is needed: Authorization: Bearer KEY"}
    end
  end

  defp posted(%{method: "POST"}), do: :ok
  defp posted(_), do: {405, [{"allow", "POST"}], "only POST: there are no sessions and no stream to GET"}

  defp parsed(conn) do
    Plug.Parsers.call(conn, @parsers)
  rescue
    Plug.Parsers.ParseError -> conn
  end

  # a notification: there is none that anything must be done for
  defp request(conn, %{"jsonrpc" => "2.0", "method" => method} = r, _)
       when is_binary(method) and not is_map_key(r, "id"),
       do: send_resp(conn, 202, "")

  defp request(conn, %{"jsonrpc" => "2.0", "method" => method, "id" => id} = r, me)
       when is_binary(method) and (is_binary(id) or is_integer(id)) do
    params = if is_map(r["params"]), do: r["params"], else: %{}

    case era(conn, method, params) do
      {:error, code, message, data} -> failed(conn, 400, id, code, message, data)
      era -> answer(conn, id, era, handle(era, method, params, me))
    end
  end

  defp request(conn, %Plug.Conn.Unfetched{}, _), do: failed(conn, 400, nil, @parse_error, "the body is to be JSON", nil)

  defp request(conn, _, _),
    do:
      failed(
        conn,
        400,
        nil,
        @invalid_request,
        "one JSON-RPC 2.0 request, with a method and an id that is text or a whole number",
        nil
      )

  # Which revision a request is of; in the newer, what the headers say must be what the body says.
  defp era(_, "initialize", _), do: :legacy

  defp era(conn, method, params) do
    meta = if is_map(params["_meta"]), do: params["_meta"], else: %{}
    said = meta[@meta <> "protocolVersion"]
    header = conn |> get_req_header("mcp-protocol-version") |> List.first()

    cond do
      said == nil and (header == nil or header in @legacy) ->
        :legacy

      said == nil and header == @modern ->
        {:error, @invalid_params, "_meta must have #{@meta}protocolVersion", nil}

      said != nil and header != said ->
        {:error, @header_mismatch, "the header MCP-Protocol-Version does not say what the body does", nil}

      said in @legacy ->
        :legacy

      (said || header) != @modern ->
        {:error, @unsupported_version, "Unsupported protocol version",
         %{"supported" => [@modern | @legacy], "requested" => said || header}}

      not is_map(meta[@meta <> "clientCapabilities"]) ->
        {:error, @invalid_params, "_meta must have #{@meta}clientCapabilities", nil}

      plain(conn, "mcp-method") != method ->
        {:error, @header_mismatch, "the header Mcp-Method does not say what the body does", nil}

      (name = named(method, params)) && plain(conn, "mcp-name") != name ->
        {:error, @header_mismatch, "the header Mcp-Name does not say what the body does", nil}

      true ->
        :modern
    end
  end

  defp named(method, params) when method in ["tools/call", "events/poll", "events/stream"], do: params["name"] || ""
  defp named("resources/read", params), do: params["uri"] || ""
  defp named(_, _), do: nil

  # what does not go into a header as it is comes as =?base64?...?=
  defp plain(conn, header) do
    value = conn |> get_req_header(header) |> List.first()

    with "=?base64?" <> rest <- value,
         true <- String.ends_with?(rest, "?="),
         {:ok, text} <- Base.decode64(String.slice(rest, 0..-3//1)) do
      text
    else
      _ -> value
    end
  end

  ## What is asked

  defp handle(:legacy, "initialize", params, me) do
    asked = params["protocolVersion"]

    {:ok,
     %{
       "protocolVersion" => if(asked in @legacy, do: asked, else: hd(@legacy)),
       "capabilities" => %{"tools" => %{}, "resources" => %{}},
       "serverInfo" => server(),
       "instructions" => Tools.instructions(me.id)
     }}
  end

  defp handle(:legacy, "ping", _, _), do: {:ok, %{}}

  defp handle(:modern, "server/discover", _, me) do
    {:ok,
     cached(300_000, %{
       "supportedVersions" => [@modern | @legacy],
       "capabilities" => %{"tools" => %{}, "resources" => %{"subscribe" => true}, "extensions" => %{@events => %{}}},
       "instructions" => Tools.instructions(me.id)
     })}
  end

  defp handle(_, "tools/list", _, me), do: {:ok, cached(300_000, %{"tools" => Tools.tools(me.id)})}

  defp handle(_, "tools/call", %{"name" => name} = params, me) when is_binary(name) do
    case Tools.call(me.id, name, params["arguments"] || %{}) do
      :no_tool -> {:error, @invalid_params, "there is no tool #{name}", nil}
      # said to the model, which can put it right
      {:error, why} -> {:ok, %{"content" => [%{"type" => "text", "text" => why}], "isError" => true}}
      {:ok, text} -> {:ok, %{"content" => [%{"type" => "text", "text" => text}], "isError" => false}}
    end
  end

  defp handle(_, "resources/list", _, me), do: {:ok, cached(0, %{"resources" => Resources.resources(me.id)})}

  defp handle(_, "resources/templates/list", _, _),
    do: {:ok, cached(300_000, %{"resourceTemplates" => Resources.templates()})}

  defp handle(_, "resources/read", %{"uri" => uri}, me) when is_binary(uri) do
    case Resources.read(me.id, uri) do
      {:ok, text} ->
        {:ok, cached(0, %{"contents" => [%{"uri" => uri, "mimeType" => "text/markdown", "text" => text}]})}

      :error ->
        {:error, @invalid_params, "Resource not found", %{"uri" => uri}}
    end
  end

  defp handle(:modern, "subscriptions/listen", params, me) do
    asked = get_in(params, ["notifications", "resourceSubscriptions"])

    seen =
      for uri <- List.wrap(asked),
          is_binary(uri),
          boards = Resources.boards_of(me.id, uri),
          boards != [],
          do: {uri, boards}

    {:stream,
     %{
       me: me,
       boards: seen |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq(),
       cursor: "now",
       quiet: @quiet,
       first: fn _ ->
         honoured = if seen == [], do: %{}, else: %{"resourceSubscriptions" => Enum.map(seen, &elem(&1, 0))}
         note("subscriptions/acknowledged", %{"notifications" => honoured})
       end,
       told: fn changes ->
         for {uri, boards} <- seen,
             Enum.any?(changes, &(&1["board"] in boards and Resources.touches?(uri, &1))),
             do: note("resources/updated", %{"uri" => uri})
       end,
       still: fn _ -> :comment end,
       ended: fn -> [] end
     }}
  end

  defp handle(:modern, "events/list", _, _), do: {:ok, %{"events" => [Resources.event()]}}

  defp handle(:modern, "events/poll", params, me) do
    with {:ok, board, cursor, truncated} <- subscribed(params, me),
         {:ok, events, cursor, more} <- Resources.events(me.id, board, params["arguments"], cursor, params["maxEvents"]) do
      {:ok,
       %{
         "events" => Enum.map(events, &Map.delete(&1, "cursor")),
         "cursor" => cursor,
         "truncated" => truncated,
         "hasMore" => more,
         "nextPollMs" => 10_000
       }}
    end
  end

  defp handle(:modern, "events/stream", params, me) do
    with {:ok, board, cursor, truncated} <- subscribed(params, me) do
      quiet =
        if is_integer(params["heartbeatMs"]), do: params["heartbeatMs"] |> max(@shortest) |> min(@quiet), else: @quiet

      {:stream,
       %{
         me: me,
         boards: [board["id"]],
         cursor: cursor,
         quiet: quiet,
         first: &note("events/active", %{"cursor" => &1, "truncated" => truncated, "heartbeatMs" => quiet}),
         told: &for(e <- Resources.occurrences(me.id, board, params["arguments"], &1), do: note("events/event", e)),
         still: &note("events/heartbeat", %{"cursor" => &1}),
         ended: fn ->
           [
             note("events/terminated", %{
               "error" => %{
                 "code" => @event_forbidden,
                 "message" => "Forbidden",
                 "data" => %{"reason" => "no longer allowed"}
               }
             })
           ]
         end
       }}
    end
  end

  defp handle(_, method, _, _) when method in ["tools/call", "resources/read"],
    do: {:error, @invalid_params, "#{method} is missing what it is to be done with", nil}

  defp handle(_, method, _, _), do: {:error, @no_method, "Method not found: #{method}", nil}

  # what is asked for with an event: the board, and where to begin
  defp subscribed(params, me) do
    with :known <- if(params["name"] == Resources.event()["name"], do: :known, else: :unknown),
         {:ok, board} <- Resources.event_board(me.id, params["arguments"]),
         {:ok, %{"cursor" => cursor}} <- Changes.since(me.id, params["cursor"] || "now", 0),
         {:ok, from, truncated} <- floor(me.id, cursor, params["cursor"] && params["maxAgeMs"]) do
      {:ok, board, from, truncated}
    else
      :unknown -> {:error, @event_not_found, "NotFound", %{"kind" => "event"}}
      {:forbidden, why} -> {:error, @event_forbidden, why, nil}
      {:error, why} -> {:error, @invalid_params, to_string(why), nil}
    end
  end

  # Where to begin when no more than `age` is wanted, and whether that passes something over.
  defp floor(me, cursor, age) when is_integer(age) and age in 0..100_000_000_000 do
    with {:ok, oldest} <- Changes.cursor_at(me, DateTime.add(DateTime.utc_now(), -age, :millisecond)),
         {:ok, %{"changes" => first}} <- Changes.since(me, cursor, 1) do
      if Enum.any?(first, &(place(&1["cursor"]) <= place(oldest))), do: {:ok, oldest, true}, else: {:ok, cursor, false}
    end
  end

  defp floor(_, cursor, _), do: {:ok, cursor, false}

  defp place(cursor), do: cursor |> String.split("-") |> Enum.map(&String.to_integer/1)

  ## A stream that stays open

  # One process for each, the connection's own. What is told is read from the change log as the one who asked, so what they may no longer
  # see is not told; and that their key still holds is looked at with everything that is sent.
  defp stream(conn, id, s) do
    for board <- s.boards, do: Changes.subscribe(board)
    {:ok, %{"cursor" => cursor}} = Changes.since(s.me.id, s.cursor, 0)

    conn =
      conn
      |> put_resp_content_type("text/event-stream")
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-accel-buffering", "no")
      # what is still told to this process when it ends goes with it
      |> put_resp_header("connection", "close")
      |> send_chunked(200)

    conn =
      with {:ok, conn} <- send_all(conn, id, [s.first.(cursor)]), do: follow(conn, id, s, cursor), else: (_ -> conn)

    for board <- s.boards, do: Phoenix.PubSub.unsubscribe(Graphboard.PubSub, "changes:" <> board)
    conn
  end

  defp follow(conn, id, s, cursor) do
    with true <- holds?(s),
         {:ok, %{"changes" => changes, "cursor" => next}} <- Changes.since(s.me.id, cursor),
         changes = Enum.filter(changes, &(&1["board"] in s.boards)),
         {:ok, conn} <- send_all(conn, id, s.told.(changes)) do
      if next == cursor, do: waited(conn, id, s, cursor), else: follow(conn, id, s, next)
    else
      false -> finish(conn, id, s.ended.())
      _ -> conn
    end
  end

  defp waited(conn, id, s, cursor) do
    receive do
      {Changes, _, _} ->
        flush()
        follow(conn, id, s, cursor)

      # the server stops, and would wait for this one
      {:EXIT, _, _} ->
        finish(conn, id, [])
    after
      # the client is gone when this cannot be written
      s.quiet ->
        case send_all(conn, id, [s.still.(cursor)]) do
          {:ok, conn} -> follow(conn, id, s, cursor)
          _ -> conn
        end
    end
  end

  # they are all in what is read next
  defp flush do
    receive do
      {Changes, _, _} -> flush()
    after
      0 -> :ok
    end
  end

  defp holds?(s) do
    s.me.holds?.() and
      (s.boards == [] or MapSet.subset?(MapSet.new(s.boards), MapSet.new(Access.boards(s.me.id), & &1["id"])))
  end

  defp finish(conn, id, notes) do
    last = %{
      "jsonrpc" => "2.0",
      "id" => id,
      "result" => %{"resultType" => "complete", "_meta" => %{(@meta <> "subscriptionId") => id}}
    }

    with {:ok, conn} <- send_all(conn, id, notes), {:ok, conn} <- write(conn, last), do: conn, else: (_ -> conn)
  end

  defp note(method, params), do: %{"jsonrpc" => "2.0", "method" => "notifications/" <> method, "params" => params}

  defp send_all(conn, id, notes) do
    Enum.reduce_while(notes, {:ok, conn}, fn note, {:ok, conn} ->
      case write(conn, with(%{} <- note, do: put_in(note, ["params", "_meta"], %{(@meta <> "subscriptionId") => id}))) do
        {:ok, conn} -> {:cont, {:ok, conn}}
        error -> {:halt, error}
      end
    end)
  end

  defp write(conn, :comment), do: chunk(conn, ":\n\n")
  defp write(conn, message), do: chunk(conn, ["data: ", JSON.encode_to_iodata!(message), "\n\n"])

  ## Answers

  defp answer(conn, id, _, {:stream, s}) do
    if Changes.place(s.me.id),
      do: stream(conn, id, s),
      else: failed(conn, 429, id, @invalid_request, "this key has too many streams open", nil)
  end

  # an older client may refuse a result with fields that its revision does not have
  defp answer(conn, id, :legacy, {:ok, result}), do: succeeded(conn, id, Map.drop(result, ["ttlMs", "cacheScope"]))

  defp answer(conn, id, :modern, {:ok, result}) do
    extra = %{"resultType" => "complete", "_meta" => %{(@meta <> "serverInfo") => server()}}
    succeeded(conn, id, Map.merge(result, extra))
  end

  # to a client of an earlier revision 404 says that its session is over
  defp answer(conn, id, :modern, {:error, @no_method, message, data}),
    do: failed(conn, 404, id, @no_method, message, data)

  defp answer(conn, id, _, {:error, code, message, data}), do: failed(conn, 200, id, code, message, data)

  defp succeeded(conn, id, result), do: json(conn, 200, %{"jsonrpc" => "2.0", "id" => id, "result" => result})

  defp failed(conn, status, id, code, message, data) do
    error = %{"code" => code, "message" => message}
    error = if data, do: Map.put(error, "data", data), else: error
    body = %{"jsonrpc" => "2.0", "error" => error}
    json(conn, status, if(id, do: Map.put(body, "id", id), else: body))
  end

  defp json(conn, status, body),
    do: conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode_to_iodata!(body)) |> halt()

  # what depends on who asks is for them alone
  defp cached(ms, result), do: Map.merge(result, %{"ttlMs" => ms, "cacheScope" => "private"})

  defp server, do: %{"name" => "graphboard", "version" => :graphboard |> Application.spec(:vsn) |> to_string()}
end

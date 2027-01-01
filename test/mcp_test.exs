defmodule Graphboard.MCPTest do
  use Graphboard.Case, async: true
  import Phoenix.ConnTest, only: [build_conn: 0, dispatch: 5]
  import Plug.Conn
  alias Graphboard.Web.MCP.Resources
  @endpoint Graphboard.Web.Endpoint
  @version "2026-07-28"
  @meta "io.modelcontextprotocol/"

  defp body(method, params, id \\ 1) do
    meta = %{(@meta <> "protocolVersion") => @version, (@meta <> "clientCapabilities") => %{}}
    %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => Map.put(params, "_meta", meta)}
  end

  # as the newer revision has it, unless `headers` says otherwise (nil takes one away)
  defp headers(who, %{"method" => method, "params" => params}, more) do
    %{
      "content-type" => "application/json",
      "authorization" => "Bearer #{who["key"]}",
      "mcp-protocol-version" => @version,
      "mcp-method" => method,
      "mcp-name" => params["name"] || params["uri"]
    }
    |> Map.merge(more)
    |> Enum.reject(fn {_, v} -> v == nil end)
  end

  defp post(who, body, more \\ %{}) do
    conn =
      Enum.reduce(headers(who, body, more), build_conn(), fn {k, v}, c -> put_req_header(c, k, v) end)
      |> dispatch(@endpoint, :post, "/mcp", JSON.encode!(body))

    {conn.status, if(conn.resp_body != "", do: JSON.decode!(conn.resp_body)), conn}
  end

  defp ask(who, method, params \\ %{}) do
    {200, %{"id" => 1, "result" => result}, _} = post(who, body(method, params))
    result
  end

  defp tool(who, name, args) do
    %{"content" => [%{"type" => "text", "text" => text}], "isError" => error} =
      ask(who, "tools/call", %{"name" => name, "arguments" => args})

    {if(error, do: :error, else: :ok), text}
  end

  test "says what it is, and what it offers", %{ann: ann, n: n} do
    assert %{
             "resultType" => "complete",
             "supportedVersions" => [@version | _],
             "cacheScope" => "private",
             "ttlMs" => 300_000,
             "instructions" => instructions,
             "capabilities" => %{"extensions" => %{"io.modelcontextprotocol/events" => %{}}},
             "_meta" => %{"io.modelcontextprotocol/serverInfo" => %{"name" => "graphboard"}}
           } = ask(ann, "server/discover")

    assert instructions =~ "Boards: anns#{n}."
    # without the kinds of ontologies that other tests take: those have a bound of their own
    {:ok, :ok} = Graphboard.Vocabulary.keep(ann["id"], "anns#{n}", ["work"])
    %{"tools" => tools} = ask(ann, "tools/list")
    assert ["recall", "about", "remember", "forget", "changes", "ontologies"] = Enum.map(tools, & &1["name"])

    assert ["recall", "about", "changes", "ontologies"] =
             for(t <- tools, t["annotations"]["readOnlyHint"], do: t["name"])

    assert ["remember", "forget"] = for(t <- tools, t["annotations"]["destructiveHint"], do: t["name"])

    # an agent pays for these in every conversation. The kinds that other tests add, a word and a number, are not counted
    assert tools |> JSON.encode!() |> String.replace(~r/\b[A-Za-z]+\d+, /, "") |> byte_size() < 8_000
    assert inspect(tools, limit: :infinity, printable_limit: :infinity) =~ "supersedes"
  end

  test "ontologies: which kinds here fit, and which published ones could be taken", %{ann: ann} do
    {:ok, found} = tool(ann, "ontologies", %{"words" => "requirement sensor"})
    assert found =~ "**systems**" and found =~ "- Requirement: something that must hold"
    assert found =~ "Published, not taken yet" and found =~ "SOSA"
    refute found =~ "**papers**"

    {:ok, all} = tool(ann, "ontologies", %{})
    assert all =~ "**papers**" and all =~ "**systems**"
    # a list of them all, not of all their kinds
    refute all =~ "- Requirement"

    assert {:ok, "No vocabulary here has these words."} = tool(ann, "ontologies", %{"words" => "zzyzx"})
    assert {:error, _} = tool(ann, "ontologies", %{"q" => "x"})
  end

  test "remember, recall, about, changes and forget, each with what the next needs", %{ann: ann, n: n} do
    board = "anns#{n}"
    {:ok, start} = tool(ann, "changes", %{})
    [_, cursor] = Regex.run(~r/since "(.+)"/, start)

    {:ok, added} =
      tool(ann, "remember", %{
        "board" => board,
        "things" => [
          %{"kind" => "Decision", "key" => "D-1.#{n}", "props" => %{"title" => "Use oak"}},
          %{"kind" => "Decision", "key" => "D-2.#{n}", "status" => "provisional"}
        ],
        "links" => [
          %{"from" => "Decision/D-2.#{n}", "link" => "supersedes", "to" => "Decision/D-1.#{n}"},
          %{"from" => "Decision/D-2.#{n}", "link" => "about", "to" => "Thing/away"}
        ],
        "documents" => [%{"text" => "Oak lasts.", "title" => "Why", "about" => "Decision/D-1.#{n}"}]
      })

    assert added =~ "2 things, 1 links, 1 documents"
    assert added =~ "not on the board: Thing/away."
    [_, id] = Regex.run(~r"Decision/D-1\.#{n} has id (\S+)", added)

    {:ok, found} = tool(ann, "recall", %{"question" => "does oak last, D-1.#{n}?"})
    assert found =~ "D-1.#{n}: Use oak (Decision on #{board}, id #{id})"
    assert found =~ ~r/\[1\] #{board}: (note:\w+), \d{4}-\d\d-\d\d\nOak lasts\./
    [_, source] = Regex.run(~r/(note:\w+)/, found)

    for word <- [id, String.upcase(id), "Decision/D-1.#{n}", "D-1.#{n}"] do
      {:ok, about} = tool(ann, "about", %{"things" => [word]})

      assert about =~ "**D-1.#{n}** (Decision): Use oak" and about =~ "Oak lasts." and
               about =~ "supersedes this: D-2.#{n}"
    end

    {:ok, near} = tool(ann, "about", %{"things" => [id], "hops" => 1})
    assert near =~ ~r/- D-2\.#{n} \(Decision, 1 away, id \S{36}\)/ and near =~ "- D-2.#{n} supersedes D-1.#{n}"

    # what is written is told a moment later
    {:ok, %{"changes" => [_ | _]}} = Changes.wait(ann["id"], cursor, 100, 5_000)
    {:ok, changed} = tool(ann, "changes", %{"since" => cursor, "limit" => 2})
    assert changed =~ "ann#{n} added Decision/D-1.#{n} on #{board}, id #{id}"
    assert changed =~ "D-2.#{n} (provisional)" and changed =~ "There is more."
    [_, cursor] = Regex.run(~r/since "(.+)"/, changed)
    {:ok, rest} = tool(ann, "changes", %{"since" => cursor})

    assert rest =~ "added link: D-2.#{n} supersedes D-1.#{n}" and rest =~ "added document \"Why\"" and
             rest =~ "That is all."

    refute rest =~ "added Decision/D-1.#{n}"
    # by the time of day too
    {:ok, today} = tool(ann, "changes", %{"since" => Date.to_iso8601(Date.utc_today())})
    assert today =~ "added Decision/D-1.#{n}"
    {:ok, later} = tool(ann, "changes", %{"since" => "2999-01-01"})
    assert later =~ "Nothing changed."

    # the same again changes nothing
    again = %{
      "board" => board,
      "documents" => [%{"text" => "Oak lasts.", "title" => "Why", "about" => "Decision/D-1.#{n}"}]
    }

    assert {:ok, "New or changed on " <> rest} = tool(ann, "remember", again)
    assert rest =~ "0 things, 0 links, 0 documents"

    assert {:ok, gone} =
             tool(ann, "forget", %{"board" => board, "things" => [id, "Thing/away"], "documents" => [source]})

    assert gone =~ "1 things and 1 documents. The rest was not on this board"
    assert {:error, "Nothing is known by" <> _} = tool(ann, "about", %{"things" => [id]})
  end

  test "a wrong call is told how to be put right, and changes nothing", %{ann: ann, n: n} do
    thing = %{"kind" => "Thing", "key" => "k#{n}"}
    good = %{"board" => "anns#{n}", "things" => [thing]}

    for {name, args, why} <- [
          {"recall", %{}, "`question` is needed in the arguments. It takes: boards, limit, question."},
          {"recall", %{"question" => "x", "k" => 1}, "There is no `k` in the arguments."},
          {"recall", %{"question" => 7}, "`question` is to be of type string."},
          {"recall", %{"question" => " "}, "`question` is empty."},
          {"recall", %{"question" => "x", "limit" => 1000}, "`limit` is a whole number from 1 to 20."},
          {"recall", %{"question" => "x", "boards" => ["none"]},
           "You can see no board called none. You can see: anns#{n}."},
          {"recall", "x", "the arguments is to be of type object."},
          {"about", %{"things" => []}, "Name at least one thing"},
          {"about", %{"things" => List.duplicate("x", 6)}, "`things` takes at most 5, and has 6."},
          {"about", %{"things" => ["nobody"]}, "Nothing is known by \"nobody\"."},
          {"remember", %{"board" => "anns#{n}"}, "Give at least one of `things`, `links`, `documents`."},
          {"remember", put_in(good["board"], "new#{n}"), "You may write to: anns#{n}. To make a new one"},
          {"remember", %{good | "things" => [thing, %{thing | "kind" => "Idea"}]}, "- Decision: something settled"},
          {"remember", %{good | "things" => [thing, Map.put(thing, "props", %{"title" => 5})]},
           "`title` is to be of type string."},
          {"remember", %{good | "things" => [thing, Map.put(thing, "status", "sure")]},
           "`status` is one of: confirmed, provisional."},
          {"remember", Map.put(good, "links", [%{"from" => "k#{n}", "link" => "about", "to" => "Thing/k#{n}"}]),
           "neither an id nor kind/key"},
          {"remember", Map.put(good, "links", [%{"from" => "Thing/k#{n}", "link" => "likes", "to" => "Thing/k#{n}"}]),
           "- supersedes (from Decision to Decision): takes the place of"},
          {"remember", Map.put(good, "documents", [%{"text" => "a\0b"}]), "zero byte"},
          {"remember", Map.put(good, "documents", [%{"text" => "a", "said_at" => "soon"}]), "Nothing was added."},
          {"forget", %{"board" => "anns#{n}"}, "Give at least one of"},
          {"changes", %{"since" => "yesterday"}, "`since` is the cursor at the end of an earlier answer, or a time"},
          {"changes", %{"since" => "1-9999999999999999999"}, "not a cursor"}
        ] do
      {is, text} = tool(ann, name, args)
      assert {is, text =~ why, text} == {:error, true, text}
    end

    assert {:error, _} = tool(ann, "about", %{"things" => ["Thing/k#{n}"]})
    # null is the same as not given
    assert {:ok, _} = tool(ann, "recall", %{"question" => "x", "limit" => nil})
    assert {:ok, made} = tool(ann, "remember", %{good | "board" => "new#{n}"} |> Map.put("new_board", true))
    assert made =~ "Thing/k#{n} has id"
  end

  test "boards, things and kinds can be read", %{ann: ann, bob: bob, board: b, n: n} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("elm#{n}")]})
    {:ok, _} = Access.board(ann["id"], "to do/ü#{n}")
    id = id(ann, b, "elm#{n}")
    read = fn who, uri -> post(who, body("resources/read", %{"uri" => uri})) end
    uris = ask(ann, "resources/list")["resources"] |> Enum.map(& &1["uri"])
    assert uris == ["graphboard://kinds", "graphboard://board/anns#{n}", "graphboard://board/to%20do%2F%C3%BC#{n}"]

    for uri <- uris,
        do: assert({200, %{"result" => %{"contents" => [%{"uri" => ^uri, "text" => _}]}}, _} = read.(ann, uri))

    {200, %{"result" => %{"contents" => [%{"text" => text}]}}, _} = read.(ann, "graphboard://board/anns#{n}")
    assert text =~ "elm#{n} (Thing, 0 links, id #{id})"
    {200, %{"result" => %{"contents" => [%{"text" => text}]}}, _} = read.(ann, "graphboard://thing/#{id}")
    assert text =~ "**elm#{n}** (Thing)"

    for {who, uri} <- [
          {bob, "graphboard://thing/#{id}"},
          {bob, "graphboard://board/anns#{n}"},
          {ann, "graphboard://board/%zz"},
          {ann, "x"}
        ],
        do: assert({200, %{"error" => %{"code" => -32602, "data" => %{"uri" => ^uri}}}, _} = read.(who, uri))

    assert [_, _] = ask(ann, "resources/templates/list")["resourceTemplates"]
  end

  test "kinds of an ontology are told where a board of one's own can use them, and no others", %{
    owner: owner,
    ann: ann,
    bob: bob,
    n: n
  } do
    ns = "http://example.org/told#{n}#"

    file = """
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
    <#{ns}> a owl:Ontology .
    <#{ns}Glider#{n}> a owl:Class ; rdfs:comment "it glides" .
    <#{ns}towedBy#{n}> a owl:ObjectProperty ; rdfs:domain <#{ns}Glider#{n}> .
    #{for i <- 1..45, do: "<#{ns}Extra#{n}-#{100 + i}> a owl:Class .\n"}
    """

    {:ok, onto} = Graphboard.Ontology.read(owner, %{"file" => file, "vocabulary" => "told#{n}"})
    {:ok, _} = Graphboard.Ontology.take(owner, onto, Enum.map(onto["terms"], & &1["iri"]))

    # bob's board keeps to it; ann's keeps to others, and ann may not read bob's
    {:ok, :ok} = Graphboard.Vocabulary.keep(bob["id"], "bobs#{n}", ["told#{n}"])
    {:ok, :ok} = Graphboard.Vocabulary.keep(ann["id"], "anns#{n}", ["work"])

    told = fn who ->
      tools = ask(who, "tools/list")["tools"] |> Enum.find(&(&1["name"] == "remember")) |> JSON.encode!()

      {200, %{"result" => %{"contents" => [%{"text" => resource}]}}, _} =
        post(who, body("resources/read", %{"uri" => "graphboard://kinds"}))

      wrong = %{"board" => "x", "things" => [%{"kind" => "Nope", "key" => "x"}]}
      {:error, error} = tool(who, "remember", wrong)
      {tools, resource, error}
    end

    {tools, resource, error} = told.(ann)

    for text <- [tools, resource, error],
        do: refute(text =~ ~r/Glider#{n}|towedBy#{n}|Extra#{n}|told#{n}/)

    # and the name of one is no kind for them
    assert {:error, why} =
             tool(ann, "remember", %{"board" => "anns#{n}", "things" => [%{"kind" => "Glider#{n}", "key" => "g"}]})

    assert why =~ "There is no kind of thing called Glider#{n}"

    {tools, resource, error} = told.(bob)
    assert tools =~ "Extra#{n}-101" and tools =~ "towedBy#{n}" and error =~ "Extra#{n}-101"
    assert resource =~ "- Glider#{n}: it glides" and resource =~ "Extra#{n}-145"
    # forty are named, the rest are in the resource
    assert length(Regex.scan(~r/Extra#{n}-\d+|Glider#{n}(?=,| or)/, tools)) == 40
    assert tools =~ ~r/or one of \d+ more in graphboard:\/\/kinds/

    # a board that keeps to nothing may use all: whoever may read it is told
    {:ok, _} = Access.board(ann["id"], "open#{n}")
    {tools, resource, _} = told.(ann)
    assert tools =~ "graphboard://kinds" and resource =~ "Glider#{n}"
  end

  test "a request is what its headers say, in a version that is spoken", %{ann: ann} do
    recall = body("tools/call", %{"name" => "recall", "arguments" => %{"question" => "x"}})
    encoded = "=?base64?#{Base.encode64("recall")}?="
    assert {200, _, _} = post(ann, recall)
    assert {200, _, _} = post(ann, recall, %{"mcp-name" => encoded})

    for {header, value} <- [
          {"mcp-name", nil},
          {"mcp-name", "forget"},
          {"mcp-name", "=?base64?%%?="},
          {"mcp-method", nil},
          {"mcp-method", "tools/list"},
          {"mcp-protocol-version", nil},
          {"mcp-protocol-version", "2025-11-25"}
        ],
        do: assert({400, %{"id" => 1, "error" => %{"code" => -32020}}, _} = post(ann, recall, %{header => value}))

    old = put_in(recall["params"]["_meta"][@meta <> "protocolVersion"], "1900-01-01")

    assert {400,
            %{"error" => %{"code" => -32022, "data" => %{"supported" => [@version | _], "requested" => "1900-01-01"}}},
            _} =
             post(ann, old, %{"mcp-protocol-version" => "1900-01-01"})

    bare = put_in(recall["params"]["_meta"], %{})
    assert {400, %{"error" => %{"code" => -32602}}, _} = post(ann, bare)
    {_, no_capabilities} = pop_in(recall["params"]["_meta"][@meta <> "clientCapabilities"])
    assert {400, %{"error" => %{"code" => -32602}}, _} = post(ann, no_capabilities)

    assert {404, %{"error" => %{"code" => -32601}}, _} = post(ann, body("prompts/list", %{}))
    assert {200, %{"error" => %{"code" => -32602}}, _} = post(ann, body("tools/call", %{"name" => "gql"}))
    assert {400, %{"error" => %{"code" => -32600}}, _} = post(ann, %{recall | "id" => nil})
    assert {400, %{"error" => %{"code" => -32600}}, _} = post(ann, Map.put(recall, "jsonrpc", "1.0"))
    assert {202, nil, _} = post(ann, Map.delete(recall, "id"))
  end

  test "an older client begins with a handshake, and is held to nothing", %{ann: ann, n: n} do
    old = fn method, params, more ->
      body = %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params}
      post(ann, body, Map.merge(%{"mcp-protocol-version" => nil, "mcp-method" => nil, "mcp-name" => nil}, more))
    end

    assert {200,
            %{"result" => %{"protocolVersion" => "2025-06-18", "capabilities" => capabilities, "instructions" => _}},
            conn} =
             old.("initialize", %{"protocolVersion" => "2025-06-18", "capabilities" => %{}}, %{})

    # they would wait for word of changes that never comes
    assert capabilities == %{"tools" => %{}, "resources" => %{}}
    assert get_resp_header(conn, "mcp-session-id") == []

    assert {200, %{"result" => %{"protocolVersion" => "2025-11-25"}}, _} =
             old.("initialize", %{"protocolVersion" => "2024-11-05"}, %{})

    version = %{"mcp-protocol-version" => "2025-11-25"}
    # nothing that their revision does not know: some refuse it
    assert {200, %{"result" => empty}, _} = old.("ping", %{}, version)
    assert empty == %{}
    assert {200, %{"result" => %{"tools" => [_ | _]} = list}, _} = old.("tools/list", %{}, version)
    assert Map.keys(list) == ["tools"]
    call = %{"name" => "recall", "arguments" => %{"question" => "x#{n}"}}
    assert {200, %{"result" => %{"isError" => false}}, _} = old.("tools/call", call, version)
    # 404 would tell them that a session is over
    assert {200, %{"error" => %{"code" => -32601}}, _} = old.("subscriptions/listen", %{}, version)
  end

  test "only with a key, only by POST, and not from the page of another site", %{ann: ann} do
    list = body("tools/list", %{})
    assert {401, _, conn} = post(ann, list, %{"authorization" => "Bearer gb_wrong"})
    assert [~s(Bearer realm="graphboard", error="invalid_token")] = get_resp_header(conn, "www-authenticate")
    assert {401, _, conn} = post(ann, list, %{"authorization" => nil})
    assert [~s(Bearer realm="graphboard")] = get_resp_header(conn, "www-authenticate")

    # what a browser holds is not a key
    cookie = browser(ann).resp_cookies["graphboard"].value
    assert {401, _, _} = post(ann, list, %{"authorization" => nil, "cookie" => "graphboard=#{cookie}"})

    # the first is what a page sends whose own name was made to point here
    for origin <- ["http://www.example.com", "http://127.0.0.1:81", "https://evil.example", "null"],
        do: assert({403, _, _} = post(ann, list, %{"origin" => origin}))

    for method <- [:get, :delete] do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{ann["key"]}")
        |> dispatch(@endpoint, method, "/mcp", nil)

      assert {conn.status, get_resp_header(conn, "allow")} == {405, ["POST"]}
    end
  end

  ## Streams, over a connection of their own

  defp open(who, method, params) do
    body = body(method, params, "s1")
    json = JSON.encode!(body)
    headers = headers(who, body, %{"content-length" => byte_size(json), "host" => "127.0.0.1"})

    {:ok, socket} =
      :gen_tcp.connect(~c"127.0.0.1", Application.fetch_env!(:graphboard, :alone)[:port], [:binary, active: false])

    lines = Enum.map_join(headers, fn {k, v} -> "#{k}: #{v}\r\n" end)
    :ok = :gen_tcp.send(socket, "POST /mcp HTTP/1.1\r\n#{lines}\r\n#{json}")
    socket
  end

  # the next message that `wanted?` takes; `:closed` when there is no more. A chunk of the answer is one message.
  defp next(socket, wanted? \\ fn _ -> true end, wait \\ 5_000) do
    buffer = Process.get(socket, "")

    case String.split(buffer, "\n\n", parts: 2) do
      [message, rest] ->
        Process.put(socket, rest)

        case Regex.run(~r/data: (.+)/, message) do
          [_, json] -> with(m = JSON.decode!(json), do: if(wanted?.(m), do: m, else: next(socket, wanted?, wait)))
          nil -> next(socket, wanted?, wait)
        end

      _ ->
        case :gen_tcp.recv(socket, 0, wait) do
          {:ok, more} ->
            Process.put(socket, buffer <> more)
            next(socket, wanted?, wait)

          {:error, why} ->
            why
        end
    end
  end

  defp method(name), do: &(&1["method"] == "notifications/" <> name)

  defp stream(who, board, more \\ %{}),
    do: open(who, "events/stream", Map.merge(%{"name" => "board.changed", "arguments" => %{"board" => board}}, more))

  defp listeners(board), do: Registry.count_match(Graphboard.PubSub, "changes:" <> board, :_)
  defp until(true?), do: Enum.any?(1..100, fn _ -> true?.() || (Process.sleep(50) && false) end)

  test "two agents watch a board, and each is told what the other writes, once for each time", %{
    ann: ann,
    bob: bob,
    board: b,
    n: n
  } do
    Access.grant(ann["id"], "anns#{n}", bob["name"], "write")
    [a, c] = for who <- [ann, bob], do: stream(who, "anns#{n}")

    for s <- [a, c],
        do:
          assert(
            %{"params" => %{"cursor" => _, "truncated" => false, "_meta" => %{(@meta <> "subscriptionId") => "s1"}}} =
              next(s, method("events/active"))
          )

    things = fn name, count -> %{"nodes" => for(i <- 1..count, do: thing("#{name}#{i}"))} end
    {:ok, _} = Graph.add(ann["id"], b, things.("a", 25))
    {:ok, _} = Graph.add(bob["id"], b, things.("b", 1))

    assert %{
             "params" => %{
               "name" => "board.changed",
               "cursor" => cursor,
               "eventId" => _,
               "timestamp" => _,
               "data" => data
             }
           } = next(c, method("events/event"))

    assert %{
             "by" => by,
             "changes" => [%{"said" => "Thing/a" <> _, "op" => "added", "id" => _} | _] = first,
             "more" => 5,
             "board" => _
           } = data

    assert {by, length(first)} == {ann["name"], 20}
    # ann is not told of her own
    assert %{"params" => %{"data" => %{"changes" => [%{"said" => "Thing/b1"}]}}} = next(a, method("events/event"))
    assert :timeout == next(c, method("events/event"), 200)
    for s <- [a, c], do: :gen_tcp.close(s)

    # and what came while away is had by the cursor
    {:ok, _} = Graph.add(ann["id"], b, things.("late", 1))
    s = stream(bob, "anns#{n}", %{"cursor" => cursor})
    assert %{"params" => %{"data" => %{"changes" => [%{"said" => "Thing/late1"}]}}} = next(s, method("events/event"))
    :gen_tcp.close(s)
  end

  test "a connection that drops is let go, and leaves others as they are", %{ann: ann, bob: bob, board: b, n: n} do
    [a, c] = for _ <- 1..2, do: stream(ann, "anns#{n}", %{"heartbeatMs" => 1})
    for s <- [a, c], do: assert(%{"params" => %{"heartbeatMs" => 1_000}} = next(s))
    assert listeners(b) == 2
    :gen_tcp.close(a)
    # it is noticed when the next sign of life cannot be written
    assert until(fn -> listeners(b) == 1 end)
    assert %{"params" => %{"cursor" => _}} = next(c, method("events/heartbeat"))
    Access.grant(ann["id"], "anns#{n}", bob["name"], "write")
    {:ok, _} = Graph.add(bob["id"], b, %{"nodes" => [thing("x")]})
    assert %{} = next(c, method("events/event"))
    :gen_tcp.close(c)
    assert until(fn -> listeners(b) == 0 end)
  end

  test "whoever loses access, or their key, is told no more", %{owner: owner, ann: ann, bob: bob, board: b, n: n} do
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")

    s = stream(bob, "anns#{n}", %{"heartbeatMs" => 1_000})
    k = stream(ann, "anns#{n}", %{"heartbeatMs" => 1_000})
    for x <- [s, k], do: next(x, method("events/active"))
    {:ok, :ok} = Access.grant(ann["id"], "anns#{n}", bob["name"], nil)
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("secret#{n}")]})

    assert %{"method" => "notifications/events/terminated", "params" => %{"error" => %{"code" => -32024}}} =
             next(s, &(&1["method"] != "notifications/events/heartbeat"))

    assert %{"id" => "s1", "result" => %{"resultType" => "complete"}} = next(s)
    {:ok, _} = Access.new_key(owner, ann["id"])
    assert %{"params" => %{"error" => %{"code" => -32024}}} = next(k, method("events/terminated"))
    assert %{"result" => _} = next(k)
    assert next(k) == :closed
  end

  test "the same events, asked for from time to time", %{ann: ann, bob: bob, board: b, n: n} do
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")

    poll = fn who, more ->
      post(
        who,
        body("events/poll", Map.merge(%{"name" => "board.changed", "arguments" => %{"board" => "anns#{n}"}}, more))
      )
    end

    assert [%{"name" => "board.changed", "delivery" => ["push", "poll"]}] = ask(bob, "events/list")["events"]
    {200, %{"result" => %{"events" => [], "cursor" => start}}, _} = poll.(bob, %{"cursor" => nil})
    for i <- 1..3, do: {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("p#{i}")]})
    assert until(fn -> match?({:ok, %{"changes" => [_, _, _]}}, Changes.since(bob["id"], start)) end)

    {200, %{"result" => %{"events" => [e1, e2], "cursor" => cursor, "hasMore" => true, "truncated" => false}}, _} =
      poll.(bob, %{"cursor" => start, "maxEvents" => 2})

    refute e1["eventId"] == e2["eventId"]

    {200,
     %{
       "result" => %{
         "events" => [%{"data" => %{"changes" => [%{"said" => "Thing/p3"}]}}],
         "hasMore" => false,
         "cursor" => cursor
       }
     }, _} = poll.(bob, %{"cursor" => cursor})

    assert {200, %{"result" => %{"events" => []}}, _} = poll.(bob, %{"cursor" => cursor})
    # her own only when she asks for them
    assert {200, %{"result" => %{"events" => []}}, _} = poll.(ann, %{"cursor" => start})

    assert {200, %{"result" => %{"events" => [_, _, _]}}, _} =
             poll.(ann, %{"cursor" => start, "arguments" => %{"board" => "anns#{n}", "mine" => true}})

    # no older than asked for, and it says that something was passed over
    Process.sleep(20)

    assert {200, %{"result" => %{"events" => [], "truncated" => true}}, _} =
             poll.(bob, %{"cursor" => start, "maxAgeMs" => 0})

    assert {200, %{"result" => %{"events" => [_, _, _], "truncated" => false}}, _} =
             poll.(bob, %{"cursor" => start, "maxAgeMs" => 3_600_000})

    for {params, code} <- [
          {%{"name" => "other"}, -32023},
          {%{"arguments" => %{"board" => "bobs#{n}"}}, -32024},
          {%{"arguments" => %{"board" => "none"}}, -32024},
          {%{"arguments" => %{}}, -32602},
          {%{"cursor" => "zzz"}, -32602},
          {%{"cursor" => %{}}, -32602}
        ],
        do: assert({200, %{"error" => %{"code" => ^code}}, _} = poll.(ann, params))
  end

  test "a resource is told of when it changes, and only that", %{ann: ann, bob: bob, board: b, n: n} do
    {:ok, _} = Graph.add(ann["id"], b, %{"nodes" => [thing("elm"), thing("oak")]})
    # told by now, so not told again
    {:ok, %{"changes" => [_, _]}} = Changes.wait(ann["id"], nil, 100, 5_000)
    [elm, oak] = for key <- ["elm", "oak"], do: "graphboard://thing/" <> id(ann, b, key)

    s =
      open(ann, "subscriptions/listen", %{
        "notifications" => %{
          "resourceSubscriptions" => [elm, oak, "graphboard://board/bobs#{n}"],
          "toolsListChanged" => true
        }
      })

    # only what it will tell of
    assert %{"method" => "notifications/subscriptions/acknowledged", "params" => %{"notifications" => honoured}} =
             next(s)

    assert honoured == %{"resourceSubscriptions" => [elm, oak]}

    {:ok, _} =
      Graph.add(ann["id"], b, %{"nodes" => [thing("elm"), thing("fir")], "edges" => [link("fir", "about", "oak")]})

    assert %{
             "method" => "notifications/resources/updated",
             "params" => %{"uri" => ^oak, "_meta" => %{(@meta <> "subscriptionId") => "s1"}}
           } = next(s)

    {:ok, _} =
      Graph.add(ann["id"], b, %{"documents" => [%{"uri" => "u", "text" => "Tall.", "about" => ["Thing", "elm"]}]})

    assert %{"params" => %{"uri" => ^elm}} = next(s)
    :gen_tcp.close(s)

    s =
      open(bob, "subscriptions/listen", %{
        "notifications" => %{"resourceSubscriptions" => [elm, "graphboard://board/anns#{n}"]}
      })

    assert %{"params" => %{"notifications" => honoured}} = next(s)
    assert honoured == %{}
    :gen_tcp.close(s)
    assert Resources.boards_of(bob["id"], elm) == []
  end
end

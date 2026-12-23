defmodule Graphboard.EmbedTest do
  # not beside the others: it sets the embedder for all
  use Graphboard.Case, async: false
  alias Graphboard.{Embedder, Step}

  # words that mean the same have the same place in the vector, so that what is alike need not have a word in common
  @same %{"couch" => "sofa", "settee" => "sofa", "feline" => "cat"}

  defp vector(text) do
    places =
      for [w] <- Regex.scan(~r/[a-z]+\d*/, String.downcase(text)), do: :erlang.phash2(@same[w] || w, 1023) + 1

    counts = Enum.frequencies(places)
    # a little of one place in all, so that none is empty
    for i <- 0..1023, do: if(i == 0, do: 0.01, else: Map.get(counts, i, 0))
  end

  defp vectors(%{"input" => [text]}), do: {200, %{"data" => [%{"index" => 0, "embedding" => vector(text)}]}}

  defp embedder(answer \\ &vectors/1) do
    test = self()

    url =
      serve(fn body, _ ->
        send(test, {:embedded, body["input"]})
        answer.(body)
      end)

    Application.put_env(:graphboard, :embedder_url, url)
    on_exit(fn -> Application.put_env(:graphboard, :embedder_url, nil) end)
  end

  defp step(c, level \\ "write") do
    name = "embed#{c.n}"
    {:ok, %{"wants" => %{"what" => ["document"]}}} = Step.add(c.owner, %{"name" => name, "runs" => "embed"})
    on_exit(fn -> Step.remove(c.owner, name) end)
    if level, do: grant(c, name, level)
    name
  end

  defp grant(c, name, level) do
    {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", name, level)
    Step.Runner.look()
  end

  defp row(owner, name) do
    {:ok, steps} = Step.list(owner)
    Enum.find(steps, &(&1["name"] == name))
  end

  defp put(c, documents) do
    documents = for {uri, text} <- documents, do: %{"uri" => uri, "text" => text}
    {:ok, _} = Graph.add(c.ann["id"], c.board, %{"documents" => documents})
  end

  defp embedded(c, count) do
    soon(fn ->
      sql = "select count(*) as n from graphboard.passage where board = $1::text::uuid and embedding is not null"
      {:ok, %{"n" => n}} = DB.as(c.ann["id"], fn -> DB.one(sql, [c.board]) end)
      n == count
    end)
  end

  defp uris(who, question) do
    {:ok, %{"passages" => passages}} = Graph.recall(who["id"], question)
    Enum.map(passages, & &1["uri"])
  end

  test "what was there and what comes is embedded, and recall finds what has no word in common", c do
    put(c, [{"sofa", "The sofa is red."}, {"lamp", "A lamp stands outside."}])
    assert uris(c.ann, "couch") == []
    embedder()
    # no passage has its vector yet
    assert uris(c.ann, "couch") == []
    assert_received {:embedded, ["Instruct: Given a question, retrieve the passage that answers it\nQuery: couch"]}
    step(c)
    embedded(c, 2)
    assert ["sofa", "lamp"] = uris(c.ann, "couch")
    put(c, [{"cat", "The cat sleeps."}, {"lamp", "A settee and a lamp."}])
    embedded(c, 3)
    assert hd(uris(c.ann, "feline")) == "cat"
    assert "lamp" in Enum.take(uris(c.ann, "couch"), 2)
  end

  test "every passage gets its own vector", c do
    embedder()
    step(c)
    put(c, for(i <- 1..11, do: {"d#{i}", "word#{i}"}))
    embedded(c, 11)
    for i <- 1..11, do: assert(hd(uris(c.ann, "word#{i} please")) == "d#{i}")
  end

  test "with the embedder away or too slow, recall answers in time by words", c do
    put(c, [{"sofa", "The sofa is red."}])
    embedder()
    step(c)
    embedded(c, 1)

    for {url, most} <- [
          {"http://127.0.0.1:1", 900},
          {serve_slow(), 3_000}
        ] do
      Application.put_env(:graphboard, :embedder_url, url)
      {ms, found} = :timer.tc(fn -> uris(c.ann, "sofa") end, :millisecond)
      assert found == ["sofa"]
      assert ms < most
      assert uris(c.ann, "couch") == []
    end
  end

  defp serve_slow do
    plug = fn conn, _ -> Process.sleep(4_000) && Plug.Conn.send_resp(conn, 200, "{}") end

    server =
      start_supervised!({Bandit, plug: plug, ip: :loopback, port: 0, startup_log: false}, id: :slow, shutdown: 100)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  test "an embedder that fails, or gives what does not fit, stops the step until it is well", c do
    {:ok, how} = Agent.start_link(fn -> :short end)

    embedder(fn body ->
      case Agent.get(how, & &1) do
        :short -> {200, %{"data" => [%{"index" => 0, "embedding" => [1, 2]}]}}
        :other -> {200, ["what is this?"]}
        :well -> vectors(body)
      end
    end)

    name = step(c)
    put(c, [{"sofa", "The sofa is red."}])
    assert soon(fn -> row(c.owner, name)["error"] end) =~ "a vector of 1024 numbers"
    Agent.update(how, fn _ -> :other end)
    failed = row(c.owner, name)["failed"]
    assert soon(fn -> if row(c.owner, name)["failed"] > failed + 1, do: true end)
    assert row(c.owner, name)["handled"] == 0
    Agent.update(how, fn _ -> :well end)
    embedded(c, 1)
    assert soon(fn -> if row(c.owner, name)["handled"] == 1, do: true end)
  end

  test "it needs write, and says so instead of passing over", c do
    embedder()
    name = step(c, "read")
    put(c, [{"sofa", "The sofa is red."}])
    assert soon(fn -> row(c.owner, name)["error"] end) =~ "may not write"
    refute_received {:embedded, _}
    grant(c, name, "write")
    embedded(c, 1)
  end

  test "likeness shows nobody what they may not read, and hides nothing they may behind it", c do
    embedder()
    step(c)
    # words of its own, since the index keeps what other tests wrote. Hers are all nearer to the question than his
    sofa = "sofa#{c.n}"
    put(c, for(i <- 1..150, do: {"anns#{i}", "#{sofa}, #{sofa}: oak#{rem(i, 10)} elm#{rem(i, 7)} ash#{rem(i, 3)}."}))
    embedded(c, 150)

    {:ok, _} =
      Graph.add(c.bob["id"], c.bobs, %{
        "documents" => for(i <- 1..10, do: %{"uri" => "his#{i}", "text" => "Oak#{i} elm1 ash1 and one #{sofa}."})
      })

    name = "embed#{c.n}"
    {:ok, :ok} = Access.grant(c.bob["id"], "bobs#{c.n}", name, "write")
    Step.Runner.look()
    embedded(%{ann: c.bob, board: c.bobs}, 10)
    assert Enum.all?(uris(c.bob, sofa), &(&1 =~ "his"))
    assert Enum.all?(uris(c.ann, sofa), &(&1 =~ "anns"))

    # by the index too, which has everyone's: made to be used here, where the table is small
    vector = Embedder.question(sofa)

    by_index = fn who ->
      {:ok, {scans, ids}} =
        DB.as(who["id"], fn ->
          DB.all("select set_config('enable_seqscan', 'off', true), set_config('enable_sort', 'off', true)")
          ids = Graph.alike(vector, nil, 0)

          {DB.one("select pg_stat_get_xact_numscans('graphboard.passage_embedding_idx'::regclass) as n")["n"], ids}
        end)

      assert scans > 0
      ids
    end

    # his are found though 150 nearer ones that he may not read come first, and the search looks at 40 at a time; most of
    # them, which is all that such an index promises
    his = by_index.(c.bob)
    hers = by_index.(c.ann)
    assert length(his) in 5..10
    assert length(hers) > 40
    assert his -- hers == his
    # and a board that was named is the only one
    {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", c.bob["name"], "read")
    {:ok, %{"passages" => passages}} = Graph.recall(c.bob["id"], sofa, boards: ["bobs#{c.n}"])
    assert length(passages) == 8 and Enum.all?(passages, &(&1["uri"] =~ "his"))
  end

  test "with an embedder it is there from the start, once, and as it was left", c do
    assert row(c.owner, "embed") == nil
    embedder()
    on_exit(fn -> Step.remove(c.owner, "embed") end)

    start = fn ->
      before = Process.whereis(Step.Runner)
      Process.exit(before, :kill)
      soon(fn -> Process.whereis(Step.Runner) not in [nil, before] end)
      # it answers when it has begun
      :sys.get_state(Step.Runner)
    end

    start.()
    assert %{"active" => true, "runs" => "embed", "read" => []} = row(c.owner, "embed")
    {:ok, _} = Step.change(c.owner, "embed", %{"active" => false})
    start.()
    assert %{"active" => false} = row(c.owner, "embed")
  end

  test "without an embedder there is no such step" do
    assert Step.built_in() == %{}

    assert {:error, "what it runs" <> _} =
             Step.add("00000000-0000-0000-0000-000000000000", %{"name" => "e", "runs" => "embed"})
  end
end

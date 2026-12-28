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

    Embedder.set(url <> "/v1/", "m")
    on_exit(fn -> Embedder.set(nil, nil) end)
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
    wait_for(fn ->
      sql =
        "select count(*) as n from graphboard.embedding where board = $1::text::uuid and passage is not null and model = $2"

      {:ok, %{"n" => n}} = DB.as(c.ann["id"], fn -> DB.one(sql, [c.board, Embedder.model()]) end)
      n == count
    end)
  end

  defp uris(who, question) do
    {:ok, %{"passages" => passages}} = Graph.recall(who["id"], question)
    Enum.map(passages, & &1["uri"])
  end

  test "a recall waits for its question's vector as long as it is set to, then goes by words alone", c do
    put(c, [{"sofa", "The sofa is red."}])
    embedder(fn body -> Process.sleep(300) && vectors(body) end)
    step(c)
    embedded(c, 1)
    assert uris(c.ann, "couch") == ["sofa"]
    Embedder.set(Embedder.url(), "m", 100)
    assert uris(c.ann, "couch") == []
    assert uris(c.ann, "sofa") == ["sofa"]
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

  test "of a document that changed only what is new is embedded, and with a new model all of it", c do
    embedder()
    name = step(c)
    long = fn word -> "## #{word}\n\n#{word} " <> String.duplicate("goes on and on ", 20) end
    put(c, [{"book", Enum.map_join(~w(sofa lamp cat), "\n\n", long)}])
    embedded(c, 3)

    done = fn ->
      receive do
        {:embedded, [text]} -> [text | done_more()]
      after
        0 -> []
      end
    end

    done.()
    put(c, [{"book", Enum.map_join(~w(sofa zebra cat), "\n\n", long)}])
    embedded(c, 3)
    assert [text] = done.()
    assert text =~ "zebra"
    {:ok, :ok} = Step.again(c.owner, name)
    assert Enum.any?(1..60, fn _ -> Process.sleep(50) && length(Process.info(self(), :messages) |> elem(1)) >= 3 end)
    assert length(done.()) == 3
  end

  defp done_more do
    receive do
      {:embedded, [text]} -> [text | done_more()]
    after
      0 -> []
    end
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
      Embedder.set(url, "m")
      {ms, found} = :timer.tc(fn -> uris(c.ann, "sofa") end, :millisecond)
      assert found == ["sofa"]
      assert ms < most
      assert uris(c.ann, "couch") == []
    end
  end

  test "one that is still starting is not asked, and one that is well is waited for while it wakes", c do
    put(c, [{"sofa", "The sofa is red."}])
    embedder()
    step(c)
    embedded(c, 1)
    test = self()

    server = fn health ->
      serve_plug(fn
        %{method: "GET", request_path: "/health"} = conn, _ ->
          Plug.Conn.send_resp(conn, health, "{}")

        conn, _ ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test, {:asked, health})
          Process.sleep(1_500)
          {200, answer} = body |> JSON.decode!() |> vectors()
          Plug.Conn.send_resp(conn, 200, JSON.encode!(answer))
      end)
    end

    Embedder.set(server.(503), "m")
    assert uris(c.ann, "couch") == []
    refute_received {:asked, 503}
    # there is no such address: it is taken to be well
    for health <- [200, 404] do
      Embedder.set(server.(health), "m")
      assert uris(c.ann, "couch") == ["sofa"]
      assert_received {:asked, ^health}
    end
  end

  defp serve_slow, do: serve_plug(fn conn, _ -> Process.sleep(4_000) && Plug.Conn.send_resp(conn, 200, "{}") end)

  defp serve_plug(plug) do
    server =
      start_supervised!({Bandit, plug: plug, ip: :loopback, port: 0, startup_log: false}, id: make_ref(), shutdown: 100)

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
    assert wait_for(fn -> row(c.owner, name)["error"] end) =~ "a vector of 1024 numbers"
    Agent.update(how, fn _ -> :other end)
    failed = row(c.owner, name)["failed"]
    assert wait_for(fn -> if row(c.owner, name)["failed"] > failed + 1, do: true end)
    assert row(c.owner, name)["handled"] == 0
    Agent.update(how, fn _ -> :well end)
    # the next try is some seconds away; a change of the step does not wait for it
    {:ok, _} = Step.change(c.owner, name, %{"active" => true})
    embedded(c, 1)
    assert wait_for(fn -> if row(c.owner, name)["handled"] == 1, do: true end)
  end

  test "it needs write, and says so instead of passing over", c do
    embedder()
    name = step(c, "read")
    put(c, [{"sofa", "The sofa is red."}])
    assert wait_for(fn -> row(c.owner, name)["error"] end) =~ "may not write"
    refute_received {:embedded, _}
    grant(c, name, "write")
    embedded(c, 1)
  end

  test "likeness shows nobody what they may not read, and hides nothing they may behind it", c do
    embedder()
    step(c)

    # his are as near to the question as hers, and among them. They go afterwards: an index of very many that are nearly the same,
    # as these would become when the tests are repeated, loses some
    on_exit(fn ->
      for {who, board} <- [{c.ann, "anns#{c.n}"}, {c.bob, "bobs#{c.n}"}],
          do: {:ok, :ok} = Graph.forget(who["id"], board, %{"all" => true})
    end)

    sofa = "sofa#{c.n}"
    text = &"#{sofa}, #{sofa}: oak#{rem(&1, 10)} elm#{rem(&1, 7)} ash#{rem(&1, 3)}."
    put(c, for(i <- 1..150, do: {"anns#{i}", text.(i)}))
    embedded(c, 150)
    his = for i <- 1..75, do: %{"uri" => "his#{i}", "text" => text.(i)}
    {:ok, _} = Graph.add(c.bob["id"], c.bobs, %{"documents" => his})
    {:ok, :ok} = Access.grant(c.bob["id"], "bobs#{c.n}", "embed#{c.n}", "write")
    Step.Runner.look()
    embedded(%{ann: c.bob, board: c.bobs}, 75)
    assert ["his" <> _ | _] = uris = uris(c.bob, sofa)
    assert length(uris) == 8 and Enum.all?(uris, &(&1 =~ "his"))
    assert Enum.all?(uris(c.ann, sofa), &(&1 =~ "anns"))

    index = "embedding_passage_" <> (:crypto.hash(:md5, "m") |> Base.encode16(case: :lower) |> String.slice(0, 12))
    # by the index too, which has everyone's: made to be used here, where the table is small
    Postgrex.query!(superuser(), "reindex index graphboard.#{index}", [])
    vector = Embedder.question(sofa)

    by_index = fn who ->
      {:ok, {scans, ids}} =
        DB.as(who["id"], fn ->
          DB.all("select set_config('enable_seqscan', 'off', true), set_config('enable_sort', 'off', true)")
          ids = Graph.alike(vector, nil, 60, 0)

          {DB.one("select pg_stat_get_xact_numscans('graphboard.#{index}'::regclass) as n")["n"], ids}
        end)

      assert scans > 0
      ids
    end

    # it looks at 40 at a time, and here two of three are not his: more than 40 only if it goes on past those
    his = by_index.(c.bob)
    hers = by_index.(c.ann)
    assert length(his) > 40 and length(hers) > 40
    assert his -- hers == his
    # and a board that was named is the only one
    {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", c.bob["name"], "read")
    {:ok, %{"passages" => passages}} = Graph.recall(c.bob["id"], sofa, boards: ["bobs#{c.n}"])
    assert length(passages) == 8 and Enum.all?(passages, &(&1["uri"] =~ "his"))
  end

  test "a vector says its model: another model finds none of them until it has made its own", c do
    embedder()
    name = step(c)
    put(c, [{"sofa", "The sofa is red."}])
    embedded(c, 1)
    Embedder.set(Embedder.url(), "other")
    assert uris(c.ann, "couch") == []
    {:ok, :ok} = Step.again(c.owner, name)
    embedded(c, 1)
    assert uris(c.ann, "couch") == ["sofa"]
    # the first ones are still there
    Embedder.set(Embedder.url(), "m")
    assert uris(c.ann, "couch") == ["sofa"]
  end

  test "with an embedder it is there from the start, once, and as it was left", c do
    assert row(c.owner, "embed") == nil
    embedder()
    on_exit(fn -> Step.remove(c.owner, "embed") end)

    start = fn ->
      before = Process.whereis(Step.Runner)
      Process.exit(before, :kill)
      wait_for(fn -> Process.whereis(Step.Runner) not in [nil, before] end)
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

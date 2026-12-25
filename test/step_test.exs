defmodule Graphboard.StepTest do
  use Graphboard.Case, async: true
  alias Graphboard.Step

  # a step at a server that tells the test what it was sent, and answers as `answer` says
  defp step(%{owner: owner, n: n}, answer, more \\ %{}) do
    test = self()

    url =
      serve(fn body, headers ->
        send(test, {:sent, body, headers})
        answer.(body)
      end)

    name = "step#{n}"
    {:ok, _} = Step.add(owner, Map.merge(%{"name" => name, "runs" => url <> "/run"}, more))
    on_exit(fn -> Step.remove(owner, name) end)
    name
  end

  defp nothing(_), do: {200, nil}

  defp row(owner, name) do
    {:ok, steps} = Step.list(owner)
    Enum.find(steps, &(&1["name"] == name))
  end

  defp idle(owner, name, board) do
    wait_for(fn ->
      row = row(owner, name)
      if match?(%{"unread" => 0}, Enum.find(row["read"], &(&1["board"] == board))), do: row
    end)
  end

  # the keys of all things it was sent, in order, until `last` has come
  defp keys(last) do
    assert_receive {:sent, %{"changes" => changes}, _}, 15_000
    keys = Enum.map(changes, & &1["data"]["key"])
    if last in keys, do: keys, else: keys ++ keys(last)
  end

  defp grant(c, name, level) do
    {:ok, :ok} = Access.grant(c.ann["id"], "anns#{c.n}", name, level)
    Step.Runner.look()
  end

  defp put(c, keys), do: {:ok, _} = Graph.add(c.ann["id"], c.board, %{"nodes" => Enum.map(keys, &thing/1)})

  test "it is given what was there and what comes, each once and in order", c do
    before = for i <- 100..145, do: "a#{i}"
    for keys <- Enum.chunk_every(before, 7), do: put(c, keys)
    name = step(c, &nothing/1)
    grant(c, name, "read")
    assert keys("a145") == before
    put(c, ["b"])
    assert keys("b") == ["b"]
    assert %{"handled" => 47, "added" => 0, "failed" => 0, "error" => nil} = idle(c.owner, name, "anns#{c.n}")
    refute_received {:sent, _, _}
  end

  test "the order is that of the numbers of transactions: 9 comes before 10", c do
    # nobody else may write the log
    db = superuser()

    for {tx, key} <- [{"10", "after"}, {"9", "before"}] do
      Postgrex.query!(
        db,
        "insert into graphboard.change (tx, board, op, what, id, data) values ($1::text::xid8, $2::text::uuid, 'added', 'node', gen_random_uuid(), $3)",
        [tx, c.board, %{"key" => key}]
      )
    end

    name = step(c, &nothing/1)
    grant(c, name, "read")
    assert keys("after") == ["before", "after"]
    assert %{"handled" => 2} = idle(c.owner, name, "anns#{c.n}")
  end

  test "it gets only what it wants, and a document with its passages", c do
    name = step(c, &nothing/1, %{"wants" => %{"what" => ["document"], "op" => ["added"]}})
    other = put_in(c.n, "#{c.n}t")
    typed = step(Map.put(other, :owner, c.owner), &nothing/1, %{"wants" => %{"type" => ["part_of"]}})
    grant(c, name, "read")

    {:ok, _} =
      Graph.add(c.ann["id"], c.board, %{
        "nodes" => [thing("x"), thing("y")],
        "edges" => [link("x", "about", "y"), link("x", "part_of", "y")],
        "documents" => [%{"uri" => "u", "title" => "T", "text" => "# One\nfirst\n# Two\nsecond"}]
      })

    assert_receive {:sent, %{"step" => ^name, "board" => "anns" <> _, "changes" => [change]}, _}, 10_000
    assert %{"what" => "document", "op" => "added", "data" => %{"uri" => "u"}, "passages" => [one, two]} = change
    assert %{"n" => 0, "head" => "T One", "text" => "# One\nfirst"} = one
    assert two["text"] == "# Two\nsecond"
    grant(c, typed, "read")
    assert_receive {:sent, %{"step" => ^typed, "changes" => [%{"data" => %{"relation" => "part_of"}}]}, _}, 10_000
    idle(c.owner, name, "anns#{c.n}")
    refute_received {:sent, _, _}
  end

  test "what it adds is provisional and marked as from it, and a second step takes it up; neither is given its own",
       c do
    first =
      step(c, fn %{"changes" => changes} ->
        found = for %{"what" => "node", "data" => %{"key" => key}} <- changes, do: thing(key <> "+", %{"status" => nil})
        sure = for t <- found, do: %{thing(t["key"] <> "!") | "name" => "sure"} |> Map.put("status", "confirmed")
        {200, %{"origin" => "another", "nodes" => Enum.map(found, &Map.delete(&1, "status")) ++ sure}}
      end)

    second = step(put_in(c.n, "#{c.n}b"), &nothing/1)
    grant(c, first, "write")
    grant(c, second, "read")
    put(c, ["a"])
    seen = wait_for(fn -> if(id(c.ann, c.board, "a+!"), do: true) end)
    assert seen
    idle(c.owner, first, "anns#{c.n}")

    {:ok, rows} =
      DB.as(c.ann["id"], fn ->
        DB.all("select key, status, origin from graphboard.node where board = $1::text::uuid order by key", [c.board])
      end)

    assert [
             %{"key" => "a", "origin" => "unknown"},
             %{"key" => "a+", "status" => "provisional", "origin" => ^first},
             %{"key" => "a+!", "status" => "confirmed", "origin" => ^first}
           ] = rows

    idle(c.owner, second, "anns#{c.n}")
    sent = all_sent()
    assert ["a"] = for({^first, key} <- sent, do: key)
    assert ["a", "a+", "a+!"] = for({^second, key} <- sent, do: key) |> Enum.sort()
  end

  defp all_sent do
    receive do
      {:sent, %{"step" => step, "changes" => changes}, _} ->
        for(x <- changes, do: {step, x["data"]["key"]}) ++ all_sent()
    after
      0 -> []
    end
  end

  test "a link found again with something new about it is still provisional", c do
    add = fn props, more ->
      edge = Map.merge(%{link("x", "about", "y") | "relation" => "about"}, Map.merge(%{"props" => props}, more))
      {:ok, _} = Graph.add(c.ann["id"], c.board, %{"nodes" => [thing("x"), thing("y")], "edges" => [edge]})
      {:ok, near} = Graph.neighbours(c.ann["id"], [id(c.ann, c.board, "x")])
      hd(near["edges"])["status"]
    end

    assert add.(%{"a" => 1}, %{"status" => "provisional"}) == "provisional"
    assert add.(%{"a" => 2}, %{"status" => "provisional"}) == "provisional"
    assert add.(%{"a" => 2}, %{}) == "confirmed"
    assert add.(%{"a" => 3}, %{"status" => "provisional"}) == "confirmed"
  end

  test "after an error it keeps its place, shows why, waits, and goes on when that is over", c do
    {:ok, broken} = Agent.start_link(fn -> true end)
    answer = fn _ -> if Agent.get(broken, & &1), do: {500, %{"why" => "out of ink"}}, else: {200, %{}} end
    name = step(c, answer)
    grant(c, name, "read")
    put(c, ["a"])

    failing =
      wait_for(fn -> with %{"failed" => n} = row when n >= 2 <- row(c.owner, name), do: row, else: (_ -> nil) end)

    assert failing["error"] =~ "500" and failing["error"] =~ "out of ink"
    assert %{"handled" => 0, "read" => [%{"unread" => 1}]} = failing
    # the second wait is longer than the first
    assert DateTime.diff(failing["retry_at"], failing["error_at"], :millisecond) in 1_900..2_100
    put(c, ["b"])

    # the stream shows it once no older write is open, and other tests write too
    wait_for(fn ->
      {:ok, %{"changes" => changes}} = Graphboard.Changes.since(c.ann["id"])
      Enum.any?(changes, &(&1["data"]["key"] == "b"))
    end)

    Agent.update(broken, fn _ -> false end)
    assert %{"failed" => 0, "handled" => 2, "retry_at" => nil} = idle(c.owner, name, "anns#{c.n}")
    # the last try had both, in order
    assert List.last(all_batches()) == ["a", "b"]
  end

  test "what goes wrong on one board holds up no other", c do
    answer = fn %{"board" => board} ->
      if board == "anns#{c.n}", do: {500, %{"why" => "out of ink"}}, else: {200, %{"nodes" => [thing("done")]}}
    end

    name = step(c, answer)
    {:ok, _} = Access.grant(c.owner, "anns#{c.n}", name, "write")
    {:ok, _} = Access.grant(c.owner, "bobs#{c.n}", name, "write")
    put(c, ["a"])
    wait_for(fn -> with %{"failed" => n} when n >= 2 <- row(c.owner, name), do: true, else: (_ -> nil) end)
    {:ok, _} = Graph.add(c.bob["id"], c.bobs, %{"nodes" => [thing("b")]})
    # while the first waits, and well before its next try would come by itself
    assert wait_for(fn -> id(c.bob, c.bobs, "done") end, 40)
    assert %{"error" => "" <> _, "read" => read} = row(c.owner, name)
    assert %{"failed" => 0} = Enum.find(read, &(&1["board"] == "bobs#{c.n}"))
    assert %{"unread" => 1, "failed" => n} = Enum.find(read, &(&1["board"] == "anns#{c.n}"))
    assert n >= 2
  end

  defp all_batches do
    receive do
      {:sent, %{"changes" => changes}, _} -> [Enum.map(changes, & &1["data"]["key"]) | all_batches()]
    after
      0 -> []
    end
  end

  test "stopped in the middle of a batch, it gets that batch again, and what it does is there once", c do
    test = self()

    name =
      step(c, fn %{"changes" => changes} ->
        send(test, {:busy, self()})
        receive(do: (:go -> :ok), after: (3_000 -> :ok))
        {200, %{"nodes" => for(x <- changes, do: thing(x["data"]["key"] <> "+"))}}
      end)

    grant(c, name, "write")
    put(c, ["a", "b"])
    assert_receive {:busy, _}, 10_000
    assert keys("b") == ["a", "b"]
    # as a crash does: the runner and all its tasks are gone
    runner = Process.whereis(Step.Runner)
    Process.exit(runner, :kill)
    assert_receive {:busy, server}, 10_000
    assert keys("b") == ["a", "b"]
    refute Process.whereis(Step.Runner) == runner
    send(server, :go)
    assert %{"handled" => 2, "added" => 2} = idle(c.owner, name, "anns#{c.n}")
    assert id(c.ann, c.board, "a+") && id(c.ann, c.board, "b+")
  end

  test "without access it learns nothing, and with sight alone it cannot write", c do
    name = step(c, fn _ -> {200, %{"nodes" => [thing("mine")]}} end)
    put(c, ["secret"])
    Step.Runner.look()
    refute_receive {:sent, _, _}, 500
    assert %{"read" => [], "handled" => 0} = row(c.owner, name)
    grant(c, name, "read")
    failing = wait_for(fn -> with %{"failed" => 0} <- row(c.owner, name), do: nil end)
    assert failing["error"] == "it may not write to the board anns#{c.n}"
    assert id(c.ann, c.board, "mine") == nil
    # what was given to it later is read from its beginning, and what is taken away is not read on
    grant(c, name, "write")
    wait_for(fn -> id(c.ann, c.board, "mine") end)
    idle(c.owner, name, "anns#{c.n}")
    grant(c, name, nil)
    all_batches()
    put(c, ["later"])
    Step.Runner.look()
    refute_receive {:sent, _, _}, 500
  end

  test "it can be limited to one board, turned off, changed and started again", c do
    name = step(c, &nothing/1, %{"board" => "bobs#{c.n}"})
    grant(c, name, "read")
    {:ok, :ok} = Access.grant(c.bob["id"], "bobs#{c.n}", name, "read")
    put(c, ["anns"])
    {:ok, _} = Graph.add(c.bob["id"], c.bobs, %{"nodes" => [thing("bobs")]})
    assert keys("bobs") == ["bobs"]
    idle(c.owner, name, "bobs#{c.n}")
    assert {:ok, %{"active" => false}} = Step.change(c.owner, name, %{"active" => false})
    {:ok, _} = Graph.add(c.bob["id"], c.bobs, %{"nodes" => [thing("off")]})
    Step.Runner.look()
    refute_receive {:sent, _, _}, 500
    assert {:ok, _} = Step.change(c.owner, name, %{"active" => true})
    assert keys("off") == ["off"]
    idle(c.owner, name, "bobs#{c.n}")
    assert {:ok, :ok} = Step.again(c.owner, name)
    assert keys("off") == ["bobs", "off"]
    # with no limit it reads all it may
    assert {:ok, _} = Step.change(c.owner, name, %{"board" => nil})
    assert keys("anns") == ["anns"]
  end

  test "changed while it works, it is broken off, and does what is still to be done", c do
    test = self()

    name =
      step(c, fn _ ->
        send(test, {:busy, self()})
        receive(do: (:go -> {200, nil}), after: (3_000 -> {200, nil}))
      end)

    grant(c, name, "read")
    put(c, ["a"])
    assert_receive {:busy, _}, 10_000
    assert keys("a") == ["a"]
    # long before the first would have been answered
    assert {:ok, :ok} = Step.again(c.owner, name)
    assert_receive {:busy, _}, 1_500
    assert keys("a") == ["a"]
    assert {:ok, _} = Step.change(c.owner, name, %{"active" => false})
    refute_receive {:busy, _}, 500
    assert %{"handled" => 0, "failed" => 0} = row(c.owner, name)
    assert {:ok, _} = Step.change(c.owner, name, %{"active" => true})
    assert_receive {:busy, server}, 1_500
    send(server, :go)
    assert %{"handled" => 1} = idle(c.owner, name, "anns#{c.n}")
    # one that was done just before it was started again does not move its new place
    assert {:ok, _} = Step.change(c.owner, name, %{"active" => false})
    assert {:ok, :ok} = Step.again(c.owner, name)
    done = "select graphboard.step_done($1, $2, $3::text::uuid, '9999999', 9999999, 1, 0)"
    DB.system(done, [name, 1, c.board])
    assert %{"handled" => 1, "read" => [%{"unread" => 1}]} = row(c.owner, name)
    DB.system(done, [name, 3, c.board])
    assert %{"handled" => 2, "read" => [%{"unread" => 0}]} = row(c.owner, name)
  end

  test "a step can be changed while its batches are written down", c do
    name = step(c, &nothing/1)
    grant(c, name, "read")
    put(c, ["a"])
    idle(c.owner, name, "anns#{c.n}")
    done = "select graphboard.step_done($1, 1, $2::text::uuid, $3::text::xid8, $4, 1, 0)"

    writer =
      Task.async(fn -> for i <- 1..300, do: DB.system(done, [name, c.board, "9999999", 9_999_999 + i]) end)

    for _ <- 1..300, do: assert({:ok, _} = Step.change(c.owner, name, %{"active" => true}))
    Task.await(writer, 30_000)
  end

  test "the key comes from the environment, and a redirect is not followed with it", c do
    from = "GRAPHBOARD_STEP_TEST#{c.n}"
    test = self()
    elsewhere = serve_other(fn _, headers -> send(test, {:elsewhere, headers}) && {200, nil} end)
    name = step(c, &nothing/1, %{"key_from" => from})
    grant(c, name, "read")
    put(c, ["a"])
    assert wait_for(fn -> row(c.owner, name)["error"] end) == "#{from} is not set"
    System.put_env(from, "k-123")
    on_exit(fn -> System.delete_env(from) end)
    assert_receive {:sent, _, %{"authorization" => "Bearer k-123"}}, 10_000
    refute inspect(row(c.owner, name)) =~ "k-123"

    assert {:error, "key_from is" <> _} = Step.change(c.owner, name, %{"key_from" => "GRAPHBOARD_OWNER_KEY"})
    moved = "#{elsewhere}/moved"
    {:ok, _} = Step.change(c.owner, name, %{"runs" => moved})
    put(c, ["b"])
    assert wait_for(fn -> if (e = row(c.owner, name)["error"]) =~ "307", do: e end)
    refute_received {:elsewhere, _}
  end

  # answers 307 to itself on every path but /end
  defp serve_other(answer) do
    plug = fn conn, _ ->
      if conn.request_path == "/end" do
        {status, _} = answer.(nil, Map.new(conn.req_headers))
        Plug.Conn.send_resp(conn, status, "")
      else
        conn |> Plug.Conn.put_resp_header("location", "/end") |> Plug.Conn.send_resp(307, "")
      end
    end

    server = start_supervised!({Bandit, plug: plug, ip: :loopback, port: 0, startup_log: false}, id: :other)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  test "only an admin sees steps and changes them, and one that is wrong is refused", c do
    name = step(c, &nothing/1)
    assert {:ok, []} = Step.list(c.ann["id"])
    assert {:error, :forbidden} = Step.add(c.ann["id"], %{"name" => "eve#{c.n}", "runs" => "http://127.0.0.1:1"})
    assert {:error, :not_found} = Step.change(c.ann["id"], name, %{"active" => false})
    assert {:error, :not_found} = Step.again(c.ann["id"], name)
    assert {:error, :not_found} = Step.remove(c.ann["id"], name)

    # nor can a principal do what is the server's
    for sql <- [
          "select * from graphboard.steps_due()",
          "select graphboard.step_failed('#{name}', 1, '#{c.board}', 'x')"
        ],
        do: assert({:error, :forbidden} = DB.as(c.ann["id"], fn -> DB.all(sql) end))

    for bad <- [
          %{"runs" => "file:///etc/passwd"},
          %{"runs" => "http://u:p@h/"},
          %{"runs" => "nothing"},
          %{"wants" => %{"what" => ["all"]}},
          %{"wants" => %{"whats" => []}},
          %{"active" => nil}
        ],
        do: assert({:error, why} = Step.change(c.owner, name, bad)) && assert(is_binary(why))

    # its principal goes with it, and the name is free again
    assert {:ok, :ok} = Step.remove(c.owner, name)
    assert {:ok, _} = Step.add(c.owner, %{"name" => name, "runs" => "http://127.0.0.1:1", "active" => false})
  end
end

defmodule Graphboard.SourceTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Names, Source}

  test "decisions: titles, dates and which takes the place of which" do
    text = """
    # Decisions
    | S-1 | 2026-01-01 | **Use `foo`.** Because. |
    | S-2 | **Use bar** (2026-01-02; supersedes S-1; see S-9 and S-1). |
    not a row
    """

    d = Source.Decisions.read(text, "p", "https://x/D.md")

    assert [
             %{"key" => "S-1", "props" => %{"title" => "Use foo.", "date" => "2026-01-01"}},
             %{"key" => "S-2", "props" => %{"title" => "Use bar", "date" => "2026-01-02"}}
           ] = d["nodes"]

    assert [%{"source" => ["Decision", "S-2"], "relation" => "supersedes", "target" => ["Decision", "S-1"]}] =
             Enum.reject(d["edges"], &(&1["relation"] == "part_of"))

    assert hd(d["documents"])["uri"] == "https://x/D.md#S-1"
  end

  test "a source is read as the command line names it", %{n: n} do
    file = Path.join(System.tmp_dir!(), "graphboard-decisions-#{n}.md")
    File.write!(file, "| S-1 | 2026-01-01 | **Use foo.** Because. |\n")
    on_exit(fn -> File.rm!(file) end)

    assert %{"origin" => "decisions", "nodes" => [%{"key" => "S-1"}]} =
             Source.Decisions.read([file, "p", "https://x/D.md"])
  end

  test "git: a pull request, what it says and what it changed", %{n: n} do
    dir = Path.join(System.tmp_dir!(), "graphboard-git-#{n}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    git = fn args ->
      {_, 0} =
        System.cmd("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false" | args],
          stderr_to_stdout: true
        )
    end

    git.(~w(init -q -b main))
    File.write!(Path.join(dir, "a"), "1")
    git.(~w(add .))
    git.(~w(commit -qm first))
    git.(~w(checkout -qb topic))
    File.write!(Path.join(dir, "b"), "2")
    git.(~w(add .))
    git.(["commit", "-qm", "Say why\n\nIt was needed.\n\nCo-Authored-By: X <x@x>"])
    git.(~w(checkout -q main))
    git.(["merge", "-q", "--no-ff", "topic", "-m", "Merge pull request #7 from o/topic\n\nAdd b"])

    d = Source.Git.read(dir, "Proj", "https://x/Proj")
    assert ["Project", "PullRequest", "File"] = Enum.map(d["nodes"], & &1["type"])

    assert %{"source" => ["PullRequest", "Proj#7"], "relation" => "changes", "target" => ["File", "proj/b"]} =
             List.last(d["edges"])

    assert [%{"uri" => "https://x/Proj/pull/7", "text" => said, "title" => "Proj#7: Add b"}] = d["documents"]
    assert said =~ "It was needed." and not (said =~ "Co-Authored-By")
  end

  # Cascode writes these words too, as it goes (its `Cascode.System2.Keep.text/4`): were they others here, reading a ledger would write all of it anew
  test "the ledger: what was asked and answered, in the words Cascode keeps it in; what was called bad goes", %{
    ann: ann,
    n: n
  } do
    line = &JSON.encode!(%{"seq" => &1, "at" => "2026-12-20T15:03:30.668812Z", "entry" => &2})

    said =
      &%{
        "kind" => "decision",
        "tier" => "system2",
        "action" => &3,
        "input" => %{"text" => &1},
        "by" => %{"text" => &2}
      }

    lines = [
      line.(1, %{"kind" => "run"}),
      line.(2, said.("why?\nand how", "because", "reply")),
      line.(3, said.("sky?", "greenish", "reply")),
      line.(4, said.("hm", nil, nil)),
      line.(5, said.(String.duplicate("é", 3001), "long", "reply")),
      "{cut off"
    ]

    read = Source.Ledger.read(Enum.join(lines, "\n"), "a", "Pat")
    assert ["a/2", "a/3", "a/5"] = Enum.map(read["nodes"], & &1["key"])
    assert %{"name" => "why? and how", "type" => "Turn"} = hd(read["nodes"])
    [first, _, long] = read["documents"]
    assert first["text"] == "On 2026-12-20 15:03 UTC Pat wrote: why?\nand how\nThe assistant answered: because"
    assert %{"uri" => "ledger:a/2", "about" => ["Turn", "a/2"], "said_at" => "2026-12-20T15:03:30.668812Z"} = first
    assert long["text"] =~ ~r/wrote: é{3000} \[cut\]\nThe assistant answered: long\z/u
    assert %{"documents" => [%{"text" => short} | _]} = Source.Ledger.read(Enum.join(lines, "\n"), "a", "Pat", 4)
    assert short =~ "Pat wrote: why? [cut]\nThe assistant answered: beca [cut]"

    file = Path.join(System.tmp_dir!(), "ledger-#{n}")
    on_exit(fn -> File.rm(file) end)
    found = fn -> elem(Graph.recall(ann["id"], "greenish", boards: ["anns#{n}"]), 1)["passages"] end
    File.write!(file, Enum.join(lines, "\n"))
    assert load(ann["key"], "anns#{n}", ["ledger", file, "a", "Pat"]) =~ "3 things"
    assert [_] = found.()
    bad = line.(6, %{"kind" => "outcome", "decision" => 3, "outcome" => %{"result" => "bad", "source" => "person"}})
    File.write!(file, Enum.join(lines ++ [bad], "\n"))
    assert load(ann["key"], "anns#{n}", ["ledger", file, "a", "Pat"]) =~ "0 documents"
    assert [] = found.()
  end

  test "names keep what joins them, and end where the sentence does" do
    runs = Names.runs("Does S-340 change lib/graphboard/db.ex, or Cascode#44?")
    assert "s-340" in runs and "lib/graphboard/db.ex" in runs and "cascode#44" in runs and "does s-340 change" in runs
    assert Names.runs("") == [] and Names.runs("?!") == []
  end

  test "the statements of a file are cut at the right places" do
    assert ["create function f() as $$ begin; x; end $$ language sql", "select ';' -- a;b"] =
             DB.statements(
               "create function f() as $$ begin; x; end $$ language sql;\nselect ';' -- a;b\n;\n-- only a note\n"
             )
             |> Enum.map(&String.trim_trailing/1)
  end

  test "SysML: parts, choices, flows, what depends on what and what must hold", %{ann: ann, board: b} do
    d = Source.SysML.read(["test/fixtures/kettle.json"])
    kinds = Enum.frequencies_by(d["nodes"], & &1["type"])
    assert %{"Part" => 3, "Variation" => 2, "Variant" => 4, "Configuration" => 2, "Item" => 1, "Flow" => 1} = kinds
    assert %{"Requirement" => 1, "Verification" => 1, "Port" => 3} = kinds
    of = &Enum.find(d["nodes"], fn n -> n["key"] == "Kitchen::" <> &1 end)

    # the number an option gives stands, not what its definition leaves open
    assert %{"type" => "Attribute", "name" => "coil.watts", "props" => %{"value" => 2000}} =
             of.("kettle::heater::coil::watts")

    assert %{"name" => "safe", "props" => %{"labels" => ["R1"], "title" => "It stops when it is dry."}} = of.("safe")
    assert of.("kettle::lid")["props"] == %{"SetIn.place" => "the shop"}

    links = for %{"source" => [_, a], "relation" => r, "target" => [_, b]} <- d["edges"], do: {a, r, b}
    has = fn a, r, b -> {"Kitchen::" <> a, r, "Kitchen::" <> b} in links end
    assert has.("kettle::filling", "flows_from", "kettle::jug::spout")
    assert has.("kettle::filling", "flows_to", "kettle::heater::power")
    assert has.("kettle::filling", "carries", "Water")
    assert has.("kettle::heater", "depends_on", "kettle::base") and has.("kettle::jug", "depends_on", "kettle::heater")
    assert has.("kettle::heater", "satisfies", "safe") and has.("dryRun", "verifies", "safe")
    # what a configuration does not choose itself it has from the one it is made of
    assert Enum.sort(for {"Kitchen::mine", "chooses", v} <- links, do: v) ==
             ["Kitchen::kettle::heater::coil", "Kitchen::kettle::lid::open"]

    assert d["say"] == ["left out: 1 ActionUsage"]
    given = Map.drop(d, ["say", "under"])
    links = length(d["edges"])
    assert {:ok, %{"edges" => ^links, "missing" => []}} = Graph.add(ann["id"], b, given)
    assert {:ok, %{"nodes" => 0, "edges" => 0, "documents" => 0}} = Graph.add(ann["id"], b, given)
  end

  test "SysML again: what the model no longer says is forgotten, and what somebody else added stays", c do
    %{ann: ann, board: b, n: n} = c
    name = "anns#{n}"
    elements = "test/fixtures/kettle.json" |> File.read!() |> JSON.decode!()
    file = Path.join(System.tmp_dir!(), "graphboard-model-#{n}.json")
    on_exit(fn -> File.rm!(file) end)

    run = fn elements ->
      File.write!(file, JSON.encode!(elements))
      load(ann["key"], name, ["sysml", file])
    end

    assert run.(elements) =~ "0 ends of links missing"
    [jug, base] = for k <- ["jug", "base"], do: ["Part", "Kitchen::kettle::#{k}"]
    by_hand = %{"source" => jug, "relation" => "depends_on", "target" => base}
    {:ok, %{"edges" => 1}} = Graph.add(ann["id"], b, %{"origin" => "hand", "edges" => [by_hand]})

    gone = ["Dependency", "SatisfyRequirementUsage"]
    said = run.(Enum.reject(elements, &(&1["@type"] in gone or &1["@id"] == "Kitchen__dryRun")))
    assert said =~ "no longer so, and forgotten: Kitchen::kettle::heater depends_on Kitchen::kettle::base"
    assert said =~ "gone, and forgotten: Kitchen::dryRun"

    {:ok, %{"text" => view}} = Graph.view(ann["id"], "about", %{"text" => "jug base coil.watts", "boards" => [name]})
    assert view =~ "- depends on: base" and view =~ "- depends on this: jug\n"
    assert view =~ "**coil.watts** (Attribute)\n- value: 2000\n"
    assert run.(elements) =~ "1 things, 4 links"
  end
end

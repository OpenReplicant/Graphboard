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

  test "the ledger: what was asked and answered, and nothing of other lines" do
    line = &(&1 |> JSON.encode!())

    text =
      Enum.join(
        [
          line.(%{"seq" => 1, "at" => "2026-01-01T00:00:00Z", "entry" => %{"kind" => "run"}}),
          line.(%{
            "seq" => 2,
            "at" => "2026-01-01T00:00:01Z",
            "entry" => %{
              "kind" => "decision",
              "tier" => "system2",
              "input" => %{"text" => "why?"},
              "by" => %{"text" => "because"}
            }
          }),
          "{cut off"
        ],
        "\n"
      )

    assert %{
             "nodes" => [%{"key" => "a/2", "name" => "why?"}],
             "documents" => [%{"text" => "Asked: why?\n\nAnswered: because"}]
           } = Source.Ledger.read(text, "a")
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
end

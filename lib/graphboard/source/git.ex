defmodule Graphboard.Source.Git do
  @moduledoc "Pull requests of a repository and the files they changed, from the merge commits that GitHub writes. No network and no model."
  @behaviour Graphboard.Source

  @impl true
  def about, do: "Pull requests of a repository and the files they changed, from a clone."

  @impl true
  def args, do: "DIR NAME REPOSITORY_URL"

  @impl true
  def board, do: "projects"

  @impl true
  def read([dir, name, repo]), do: read(dir, name, repo)

  @doc "What `Graphboard.Graph.add/3` takes, from the clone at `dir`. `name` is the project's name; its key is that in lower case."
  def read(dir, name, repo) do
    project = String.downcase(name)
    prs = dir |> merges() |> Enum.flat_map(&pull(&1, name))
    # only what is still there: a file that is gone is history, and most of what an old pull request touched is
    now = dir |> git(["ls-tree", "-r", "--name-only", "HEAD"]) |> String.split("\n", trim: true) |> MapSet.new()
    files = prs |> Enum.flat_map(& &1.files) |> Enum.uniq() |> Enum.filter(&(&1 in now))

    %{
      "origin" => "git",
      "nodes" =>
        [%{"type" => "Project", "key" => project, "name" => name, "props" => %{"repository" => repo}}] ++
          for(
            p <- prs,
            do: %{
              "type" => "PullRequest",
              "key" => p.key,
              "name" => p.key,
              "props" => %{"title" => p.title, "date" => p.at, "url" => "#{repo}/pull/#{p.n}"}
            }
          ) ++
          for(f <- files, do: %{"type" => "File", "key" => "#{project}/#{f}", "name" => f}),
      "edges" =>
        for(
          p <- prs,
          do: %{"source" => ["PullRequest", p.key], "relation" => "part_of", "target" => ["Project", project]}
        ) ++
          for(
            f <- files,
            do: %{"source" => ["File", "#{project}/#{f}"], "relation" => "part_of", "target" => ["Project", project]}
          ) ++
          for(
            p <- prs,
            f <- p.files,
            f in now,
            do: %{"source" => ["PullRequest", p.key], "relation" => "changes", "target" => ["File", "#{project}/#{f}"]}
          ),
      "documents" =>
        for(
          p <- prs,
          do: %{
            "uri" => "#{repo}/pull/#{p.n}",
            "title" => "#{p.key}: #{p.title}",
            "text" => p.text,
            "about" => ["PullRequest", p.key],
            "said_at" => p.at
          }
        )
    }
  end

  # a merge, then the commits it brought in, whose messages say what was done
  defp merges(dir) do
    dir
    |> git(["log", "--first-parent", "--merges", "--format=%x1e%H%x1f%aI%x1f%s%x1f%b"])
    |> String.split("\x1e", trim: true)
    |> Enum.map(fn m -> m |> String.trim() |> String.split("\x1f") |> then(&{dir, &1}) end)
  end

  defp pull({dir, [hash, at, subject, title]}, name) do
    case Regex.run(~r/^Merge pull request #(\d+) from/, subject) do
      [_, n] ->
        title = title |> String.split("\n") |> hd() |> String.trim()
        title = if title == "", do: subject, else: title

        said =
          dir
          |> git(["log", "--no-merges", "--format=%s%n%b", "#{hash}^1..#{hash}^2"])
          |> String.replace(~r/^(Co-Authored-By|Claude-Session|Signed-off-by):.*$/mi, "")

        files = dir |> git(["diff", "--name-only", "#{hash}^1", hash]) |> String.split("\n", trim: true)
        [%{n: n, key: "#{name}##{n}", at: at, title: title, text: String.trim(title <> "\n\n" <> said), files: files}]

      nil ->
        []
    end
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", ["-C", dir | args], env: [{"GIT_OPTIONAL_LOCKS", "0"}])
    String.replace_invalid(out)
  end
end

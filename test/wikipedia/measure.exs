# How often `Graphboard.Step.Wikipedia.Article` finds the article that is meant, against the real Wikipedia: some 9 requests a case, one after another.
#   MIX_ENV=test mix run --no-start test/wikipedia/measure.exs [EMBEDDER_URL|none] [SET...]
# Sets 1 and 2 in cases.tsv were looked at while the rules were chosen; 3 was written before the last of them, and was not. In `none` nothing is meant that Wikipedia has.
alias Graphboard.Step.Wikipedia
alias Graphboard.Step.Wikipedia.Article

{:ok, _} = Application.ensure_all_started([:inets, :ssl])
{url, sets} = List.pop_at(System.argv(), 0, "none")
Graphboard.Embedder.set(if(url != "none", do: url), System.get_env("GRAPHBOARD_EMBEDDER_MODEL", "qwen3-embedding-0.6b"))
Wikipedia.set(language: "en")

cases =
  for line <- Path.join(__DIR__, "cases.tsv") |> File.stream!() |> Stream.drop(1),
      [set, subject, meant, wanted] = line |> String.trim_trailing("\n") |> String.split("\t"),
      sets == [] or set in sets,
      do: {set, subject, meant, String.split(wanted, "|")}

rows =
  for {set, subject, meant, wanted} <- cases do
    {took, found} = :timer.tc(fn -> Article.find(subject, meant, Wikipedia.settings()) end, :millisecond)

    {title, sure, others} =
      case found do
        {:ok, f} -> {f.title, f.sure, f.others}
        {:none, others} -> {"(none)", 0, others}
      end

    right = title in wanted

    IO.puts(
      "#{if right, do: "  ", else: "x "}#{subject}: #{title} #{sure}, #{took} ms#{if right, do: "", else: "; wanted #{Enum.join(wanted, " or ")}; others: #{Enum.join(others, ", ")}"}"
    )

    {set, right, sure, took}
  end

for {set, rows} <- rows |> Enum.group_by(&elem(&1, 0)) |> Enum.sort() do
  count = fn fun -> Enum.count(rows, fun) end

  by =
    for s <- [0.9, 0.7], do: "#{count.(&(elem(&1, 2) == s and elem(&1, 1)))} of #{count.(&(elem(&1, 2) == s))} at #{s}"

  middle = rows |> Enum.map(&elem(&1, 3)) |> Enum.sort() |> Enum.at(div(length(rows), 2))
  IO.puts("set #{set}: #{count.(&elem(&1, 1))} of #{length(rows)} right; #{Enum.join(by, ", ")}; median #{middle} ms")
end

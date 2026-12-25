# How well names and links are found in the labelled passages (labelled.json), without a database:
#
#     mix run --no-start test/extract/measure.exs                    the signs in the text alone, on the half that nothing was chosen on
#     mix run --no-start test/extract/measure.exs --half tune        on the other half; `--wrong` lists what was wrong
#     EXTRACT_URL=http://... EXTRACT_MODEL=... [EXTRACT_KEY=...] mix run --no-start test/extract/measure.exs --model
#                                                                    with a model, which is sent these passages and nothing else
#
# Precision: of what was found, how much is right. Recall: of what is marked, how much was found. A thing is right when its name is one that is marked, each once;
# its kind is counted apart. A link is right when both ends, their direction and its kind are.
alias Graphboard.Step.Extract.{Model, Names}

{opts, _} = OptionParser.parse!(System.argv(), strict: [half: :string, wrong: :boolean, model: :boolean])
half = opts[:half] || "report"
%{"terms" => terms, "passages" => passages} = "labelled.json" |> Path.expand(__DIR__) |> File.read!() |> JSON.decode!()
if opts[:model], do: Enum.each([:inets, :ssl], &Application.ensure_all_started/1)

ask = fn passage ->
  maybe = Names.in_text(passage["text"])

  server = %{
    url: System.fetch_env!("EXTRACT_URL"),
    key: System.get_env("EXTRACT_KEY"),
    model: System.get_env("EXTRACT_MODEL"),
    most: 100_000
  }

  case Model.read(Map.put(passage, "maybe", maybe), terms, server) do
    {:ok, found, tokens} -> Map.put(found, "tokens", tokens)
    failed -> raise "#{passage["id"]}: #{inspect(failed)}"
  end
end

alone = fn passage ->
  things = for t <- Names.in_text(passage["text"]), t["sure"], do: Map.put(t, "kind", nil)
  %{"things" => things, "links" => [], "tokens" => 0}
end

results =
  passages
  |> Enum.filter(&(&1["half"] == half or half == "all"))
  |> Task.async_stream(&{&1, if(opts[:model], do: ask, else: alone).(&1)}, max_concurrency: 4, timeout: :infinity)
  |> Enum.map(fn {:ok, {passage, found}} ->
    # the marked thing that a name means, if any
    meant = fn name ->
      Enum.find(passage["things"], fn [n, _ | more] -> Enum.any?([n | more], &(Names.key(&1) == Names.key(name))) end)
    end

    {right, more} =
      Enum.reduce(found["things"], {[], []}, fn t, {right, more} ->
        thing = Enum.find_value([t["name"] | t["labels"]], meant)

        if thing && not Enum.any?(right, &(elem(&1, 1) == thing)),
          do: {[{t, thing} | right], more},
          else: {right, [t["name"] | more]}
      end)

    links =
      for l <- found["links"],
          do: [
            l["from"] |> meant.() |> List.wrap() |> List.first(),
            l["link"],
            l["to"] |> meant.() |> List.wrap() |> List.first()
          ]

    good = Enum.filter(links, &(&1 in passage["links"]))

    if opts[:wrong] do
      left = for [n | _] = t <- passage["things"], not Enum.any?(right, &(elem(&1, 1) == t)), do: n
      kinds = for {t, [n, kind | _]} <- right, t["kind"] not in [nil, kind], do: "#{n}: #{t["kind"]}, not #{kind}"
      said = for l <- found["links"], do: "#{l["from"]} #{l["link"]} #{l["to"]}"
      wrong = for {l, s} <- Enum.zip(links, said), l not in passage["links"], do: s

      for {what, list} <- [
            {"not a thing", more},
            {"missed", left},
            {"kind", kinds},
            {"link that is wrong", wrong},
            {"link missed", passage["links"] -- links}
          ],
          list != [],
          do:
            IO.puts(
              "#{passage["id"]}  #{what}: #{Enum.map_join(list, "; ", &if(is_list(&1), do: Enum.join(&1, " "), else: &1))}"
            )
    end

    %{
      style: passage["id"] |> String.split("-") |> hd(),
      found: length(found["things"]),
      right: length(right),
      marked: length(passage["things"]),
      kinds: Enum.count(right, fn {t, [_, kind | _]} -> t["kind"] == kind end),
      links: length(links),
      good: length(good),
      stated: length(passage["links"]),
      tokens: found["tokens"] || 0
    }
  end)

part = fn a, b -> if b == 0, do: "   -", else: :io_lib.format("~4.2f", [a / b]) end
sum = fn rows, k -> rows |> Enum.map(& &1[k]) |> Enum.sum() end

IO.puts(
  "\n#{half}, #{if opts[:model], do: "with a model", else: "the text alone"}\n              passages  things: precision  recall  kind right   links: precision  recall   tokens"
)

for {name, rows} <- Enum.sort(Enum.group_by(results, & &1.style)) ++ [{"all", results}] do
  s = &sum.(rows, &1)

  IO.puts(
    "#{String.pad_trailing(name, 12)}  #{String.pad_leading("#{length(rows)}", 8)}  #{part.(s.(:right), s.(:found))} (#{s.(:right)} of #{s.(:found)})  #{part.(s.(:right), s.(:marked))} (of #{s.(:marked)})  " <>
      "#{if opts[:model], do: part.(s.(:kinds), s.(:right)), else: "   -"}        #{part.(s.(:good), s.(:links))} (#{s.(:good)} of #{s.(:links)})  #{part.(s.(:good), s.(:stated))} (of #{s.(:stated)})  #{s.(:tokens)}"
  )
end

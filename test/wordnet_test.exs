defmodule Graphboard.WordNetTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Graph, Names, Source}

  @food %{
    "1-n" => %{
      "members" => ["peanut", "groundnut"],
      "definition" => ["a pod with seeds"],
      "ili" => "i1",
      "hypernym" => ["2-n"],
      "wikidata" => ["Q1"]
    },
    "2-n" => %{
      "members" => ["nut"],
      "definition" => ["a dry fruit"],
      "partOfSpeech" => "n",
      "ili" => "i2",
      "hypernym" => ["9-n"],
      "domain_topic" => ["1-n"]
    },
    "3-n" => %{
      "members" => ["peanut butter"],
      "definition" => ["a spread"],
      "mero_substance" => ["1-n"],
      "similar" => ["2-n"]
    }
  }
  @other %{
    "9-n" => %{"members" => ["thing"], "definition" => ["what there is"], "ili" => "i9"},
    "8-n" => %{
      "members" => ["peanut"],
      "definition" => ["a small child"],
      "ili" => "i8",
      "hypernym" => ["9-n"],
      "mero_part" => ["1-n"]
    }
  }

  defp zip(files) do
    file = Path.join(System.tmp_dir!(), "graphboard-wordnet-#{System.unique_integer([:positive])}.zip")
    {:ok, {_, bytes}} = :zip.create(~c"w.zip", for({n, t} <- files, do: {~c"src/yaml/#{n}", t}), [:memory])
    File.write!(file, bytes)
    on_exit(fn -> File.rm!(file) end)
    file
  end

  defp wordnet,
    do:
      zip(%{
        "noun.food.json" => JSON.encode!(@food),
        "noun.person.json" => JSON.encode!(@other),
        "entries-p.json" =>
          ~s({"peanut": {"n": {"sense": []}}, "nut": {"n": {"form": ["nutten"]}, "v": {"form": ["nutted"]}}})
      })

  test "a subject, with what it is a kind of up to the top; what is left out is told" do
    w = Source.WordNet.read([wordnet(), "food"])
    by = Map.new(w["nodes"], &{&1["key"], &1})
    assert by |> Map.keys() |> Enum.sort() == ["ili:i1", "ili:i2", "ili:i9", "oewn:3-n"]

    assert %{"type" => "LexicalConcept", "name" => "peanut", "props" => props} = by["ili:i1"]

    assert props == %{
             "labels" => ["groundnut"],
             "definition" => "a pod with seeds",
             "subject" => "noun.food",
             "wikidata" => "Q1"
           }

    assert by["ili:i2"]["props"]["labels"] == ["nutten"]

    assert w["edges"]
           |> Enum.map(&{List.last(&1["source"]), &1["relation"], List.last(&1["target"]), &1["props"]})
           |> Enum.sort() == [
             {"ili:i1", "broader", "ili:i2", %{}},
             {"ili:i1", "part_of", "oewn:3-n", %{"how" => "substance"}},
             {"ili:i2", "broader", "ili:i9", %{}},
             {"oewn:3-n", "related", "ili:i2", %{}}
           ]

    assert w["say"] == ["links left out: 1 (domain_topic)"]
    assert length(Source.WordNet.read([wordnet()])["nodes"]) == 5

    assert_raise RuntimeError, ~r/no subject drink; there are noun.food, noun.person/, fn ->
      Source.WordNet.read([wordnet(), "drink"])
    end
  end

  test "what is not WordNet is refused" do
    assert_raise RuntimeError, ~r/no synsets/, fn -> Source.WordNet.read([zip(%{"x.json" => "{}"})]) end
    file = zip(%{"x.json" => "{}"})
    File.write!(file, "no zip")
    assert_raise RuntimeError, ~r/not a zip/, fn -> Source.WordNet.read([file]) end
  end

  test "a text does not name a meaning, before it is known or after; who asks for them gets every one", %{
    ann: ann,
    board: b
  } do
    doc =
      &%{"documents" => [%{"uri" => "d:#{&1}", "title" => "", "text" => "She is allergic to peanut and groundnut."}]}

    {:ok, _} = Graph.add(ann["id"], b, doc.(1))
    assert {:ok, %{"missing" => [], "nodes" => 5}} = Graph.add(ann["id"], b, Source.WordNet.read([wordnet()]))
    {:ok, _} = Graph.add(ann["id"], b, doc.(2))

    named = fn opts ->
      {:ok, found} = Graphboard.DB.as(ann["id"], fn -> Names.in_text("allergic to peanut", opts) end)
      for n <- found, n["board"] == b, do: n["key"]
    end

    assert named.([]) == []
    {:ok, found} = Graphboard.DB.as(ann["id"], fn -> Names.in_text("two peanuts", kinds: ["LexicalConcept"]) end)
    assert [_, _] = for(n <- found, n["board"] == b, do: "peanuts" = n["said"])
    assert Enum.sort(named.(kinds: ["LexicalConcept"])) == ["ili:i1", "ili:i8"]
    mentions = fn -> Graphboard.DB.all("select 1 from graphboard.mention where board = $1::text::uuid", [b]) end
    assert Graphboard.DB.as(ann["id"], mentions) == {:ok, []}
  end
end

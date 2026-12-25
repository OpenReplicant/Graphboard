# The sources that read structured descriptions: RDF data, Backstage catalogs, BPMN processes and OpenAPI descriptions.
defmodule Graphboard.ModelsTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Ontology, Ontology.Export, Source}

  # as `bin/graphboard-load` gives it, without what is for the loader
  defp give(by, board, stated), do: Graph.add(by["id"], board, Map.drop(stated, ~w(say under own forget)))

  defp terms(by) do
    {:ok, terms} = Graph.terms(by["id"])
    builtin = ~w(common concepts work papers systems people catalog bpmn openapi)
    Enum.map(terms, &Map.put(&1, "builtin", &1["vocabulary"] in builtin))
  end

  # what a board has, as it may be compared with another's
  defp board_of(by, name) do
    {:ok, %{"nodes" => nodes, "edges" => edges}} = Graph.picture(by["id"], boards: [name])
    of = Map.new(nodes, &{&1["id"], [&1["type"], &1["key"]]})

    {:ok, props} =
      DB.as(by["id"], fn ->
        DB.all("select id, props from graphboard.node where id = any($1::text[]::uuid[])", [Enum.map(nodes, & &1["id"])])
      end)

    props = Map.new(props, &{&1["id"], &1["props"]})

    {Enum.sort(for n <- nodes, do: {n["type"], n["key"], n["name"], n["status"], props[n["id"]]}),
     Enum.sort(for e <- edges, do: {of[e["source"]], e["relation"], of[e["target"]]})}
  end

  defp tmp(name, text) do
    dir = Path.join(System.tmp_dir!(), "graphboard-models-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    file = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, text)
    file
  end

  test "RDF: what a board gives as Turtle comes back the same, and read again changes nothing", c do
    %{ann: ann, owner: owner, board: b, n: n} = c
    name = "anns#{n}"

    {:ok, onto} =
      Ontology.read(owner, %{
        "file" => """
        @prefix owl: <http://www.w3.org/2002/07/owl#> .
        @prefix f: <http://example.org/trip#{n}#> .
        f:Boat#{n} a owl:Class . f:Harbour#{n} a owl:Class .
        f:moored#{n} a owl:ObjectProperty .
        """,
        "vocabulary" => "trip#{n}"
      })

    {:ok, _} = Ontology.take(owner, onto, Enum.map(onto["terms"], & &1["iri"]))

    stated = %{
      "nodes" => [
        %{
          "type" => "Project",
          "key" => "otter",
          "name" => "Otter \"one\"\n",
          "props" => %{"labels" => ["the otter", "ot"]}
        },
        %{
          "type" => "Decision",
          "key" => "D-#{n}",
          "name" => "D-#{n}",
          "props" => %{"title" => "Oak", "votes" => 3, "share" => 0.5, "open" => false, "a key: of its own" => "éà"}
        },
        %{"type" => "Concept", "key" => "wood", "name" => "wood", "status" => "provisional"},
        %{"type" => "Boat#{n}", "key" => "boats/1", "name" => "Ada"},
        %{"type" => "Harbour#{n}", "key" => "north", "name" => "North"}
      ],
      "edges" => [
        %{"source" => ["Decision", "D-#{n}"], "relation" => "part_of", "target" => ["Project", "otter"]},
        %{"source" => ["Project", "otter"], "relation" => "is_a", "target" => ["Concept", "wood"]},
        %{"source" => ["Boat#{n}", "boats/1"], "relation" => "moored#{n}", "target" => ["Harbour#{n}", "north"]}
      ]
    }

    {:ok, %{"nodes" => 5, "edges" => 3}} = Graph.add(ann["id"], b, stated)
    {:ok, turtle} = Export.board(ann["id"], name)
    read = Source.RDF.data(turtle, "board.ttl", terms(ann))
    assert read["say"] == []

    # into the board it came from, nothing is another
    assert {:ok, %{"nodes" => 0, "edges" => 0, "missing" => []}} = give(ann, b, read)

    {:ok, copy} = Access.board(ann["id"], "copy#{n}")
    assert {:ok, %{"nodes" => 5, "edges" => 3, "missing" => []}} = give(ann, copy, read)
    assert board_of(ann, "copy#{n}") == board_of(ann, name)
    {:ok, again} = Export.board(ann["id"], "copy#{n}")
    ids = &(&1 |> String.replace(~r/urn:uuid:[0-9a-f-]+/, "x") |> String.split("\n\n") |> Enum.sort())
    assert ids.(again) == ids.(turtle)
  end

  test "RDF: data of the kinds that are known; the rest is told, not guessed", %{ann: ann} do
    data = """
    @prefix foaf: <http://xmlns.com/foaf/0.1/> .
    @prefix skos: <http://www.w3.org/2004/02/skos/core#> .
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix prov: <http://www.w3.org/ns/prov#> .
    @prefix : <http://example.org/> .
    :pat a foaf:Person ; foaf:name "Pat"@en, "Patrice"@fr ; foaf:age 41 ; foaf:knows :sam, [ a foaf:Person ; foaf:name "Kim" ] .
    :sam a foaf:Person, owl:NamedIndividual ; skos:altLabel "Sammy" .
    :oak a skos:Concept ; skos:prefLabel "oak" ; skos:broader :wood .
    :wood a skos:Concept ; skos:prefLabel "wood\\u0000" .
    :x a :Unheard . :y :says "nothing of its kind" . :z a prov:Entity .
    :Thing a owl:Class . [] a foaf:Person .
    """

    d = Source.RDF.data(data, "people.ttl", terms(ann))
    assert d["origin"] == "rdf people.ttl"
    nodes = Map.new(d["nodes"], &{&1["name"], &1})
    assert Enum.sort(Map.keys(nodes)) == ["Kim", "Pat", "oak", "sam", "wood"]

    assert %{"type" => "Person", "key" => "http://example.org/pat", "props" => %{"age" => 41, "name" => "Patrice"}} =
             nodes["Pat"]

    assert %{"props" => %{"labels" => ["Sammy"]}} = nodes["sam"]
    assert "urn:graphboard:blank:" <> _ = nodes["Kim"]["key"]
    assert [%{"relation" => "broader", "source" => ["Concept", "http://example.org/oak"]}] = d["edges"]
    said = Enum.join(d["say"], "\n")
    assert said =~ "of no kind that the board has: 2 (example.org/Unheard, prov/Entity)"
    # `prov:Entity` is wider than a decision
    refute Enum.any?(d["nodes"], &(&1["type"] == "Decision"))
    assert said =~ "no kind at all: 1 (example.org/y)"
    assert said =~ "part of a vocabulary"
    assert said =~ "no kind of link has the predicate: 2 (0.1/knows 2 times)"
    assert said =~ "nothing to know it by: 1"
  end

  test "RDF/XML and JSON-LD say the same as Turtle; a context elsewhere is not fetched", %{ann: ann} do
    xml = """
    <?xml version="1.0"?>
    <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:skos="http://www.w3.org/2004/02/skos/core#">
      <skos:Concept rdf:about="http://example.org/oak"><skos:prefLabel xml:lang="en">oak</skos:prefLabel>
        <skos:broader><skos:Concept rdf:about="http://example.org/wood"><skos:prefLabel>wood</skos:prefLabel></skos:Concept></skos:broader>
      </skos:Concept>
    </rdf:RDF>
    """

    compact = %{
      "@context" => %{
        "@vocab" => "http://www.w3.org/2004/02/skos/core#",
        "ex" => "http://example.org/",
        "broader" => %{"@type" => "@id"},
        "label" => "prefLabel"
      },
      "@graph" => [
        %{
          "@id" => "ex:oak",
          "@type" => "Concept",
          "label" => %{"@value" => "oak", "@language" => "en"},
          "broader" => "ex:wood"
        },
        %{"@id" => "ex:wood", "@type" => "Concept", "label" => "wood"}
      ]
    }

    skos = "http://www.w3.org/2004/02/skos/core#"

    expanded = [
      %{
        "@id" => "http://example.org/oak",
        "@type" => [skos <> "Concept"],
        (skos <> "prefLabel") => [%{"@value" => "oak"}],
        (skos <> "broader") => [%{"@id" => "http://example.org/wood"}]
      },
      %{
        "@id" => "http://example.org/wood",
        "@type" => [skos <> "Concept"],
        (skos <> "prefLabel") => [%{"@value" => "wood"}]
      }
    ]

    turtle = """
    @prefix skos: <#{skos}> . @prefix ex: <http://example.org/> .
    ex:oak a skos:Concept ; skos:prefLabel "oak"@en ; skos:broader ex:wood . ex:wood a skos:Concept ; skos:prefLabel "wood" .
    """

    want = Map.take(Source.RDF.data(turtle, "a", terms(ann)), ["nodes", "edges"])
    assert %{"nodes" => [_, _], "edges" => [_]} = want

    for {text, name} <- [{xml, "a.rdf"}, {JSON.encode!(compact), "a.jsonld"}, {JSON.encode!(expanded), "a.json"}] do
      assert Map.take(Source.RDF.data(text, name, terms(ann)), ["nodes", "edges"]) == want
    end

    for {bad, why} <- [
          {~s({"@context": "https://schema.org", "@type": "Person"}), "is elsewhere"},
          {~s({"@context": {"@import": "https://example.org/c"}, "@id": "a"}), "@import"},
          {~s({"@reverse": {}}), "@reverse is not read"},
          {~s({"@context": {"a": "b:x", "b": "a:y"}, "a": "1"}), "circle"},
          {String.duplicate(~s({"http://a/b":), 200) <> "1" <> String.duplicate("}", 200), "too deeply"},
          {"{ not json", "not JSON"},
          {"@prefix a: <x> . a:b a a:c", "not Turtle"},
          {<<0xFF, 0xFE>>, "UTF-8"}
        ] do
      assert_raise RuntimeError, ~r/#{why}/, fn -> Source.RDF.data(bad, "bad", terms(ann)) end
    end
  end

  test "RDF loaded again takes back what the file no longer says, and only that", c do
    %{ann: ann, board: b, n: n} = c
    name = "anns#{n}"

    data = fn people ->
      "@prefix skos: <http://www.w3.org/2004/02/skos/core#> . @prefix : <http://example.org/> .\n" <> people
    end

    file = tmp("ideas.ttl", data.(":a a skos:Concept ; skos:related :b . :b a skos:Concept . :c a skos:Concept ."))
    {:ok, _} = Graph.add(ann["id"], b, %{"origin" => "hand", "nodes" => [thing("mine")]})
    assert load(ann["key"], name, ["rdf", file]) =~ "3 things, 1 links"

    File.write!(file, data.(":a a skos:Concept . :b a skos:Concept ."))
    said = load(ann["key"], name, ["rdf", file])
    assert said =~ "gone, and forgotten: http://example.org/c"
    assert said =~ "no longer so, and forgotten: http://example.org/a related http://example.org/b"
    {things, links} = board_of(ann, name)

    assert Enum.sort(for {_, key, _, _, _} <- things, do: key) == [
             "http://example.org/a",
             "http://example.org/b",
             "mine"
           ]

    assert links == []

    # a board that keeps to some vocabularies gets the kinds of those
    {:ok, :ok} = Graphboard.Vocabulary.keep(ann["id"], name, ["work"])
    File.write!(file, "@prefix p: <urn:graphboard:term:> . <urn:a> a p:Component . <urn:b> a p:Decision .")
    said = load(ann["key"], name, ["rdf", file])
    assert said =~ "of no kind that the board has: 1"
    assert said =~ "1 things"
  end
end

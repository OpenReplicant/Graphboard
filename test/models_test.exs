# The sources that read structured descriptions: RDF data, Backstage catalogs, BPMN processes and OpenAPI descriptions.
defmodule Graphboard.ModelsTest do
  use Graphboard.Case, async: true
  alias Graphboard.{Ontology, Ontology.Export, Source}

  # as `bin/graphboard-load` gives it, without what is for the loader
  defp give(by, board, stated), do: Graph.add(by["id"], board, Map.drop(stated, ~w(say under own forget)))

  defp terms(by) do
    {:ok, terms} = Graph.terms(by["id"])
    builtin = ~w(common concepts work papers systems people)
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

    ids =
      &(&1
        |> String.replace(~r/urn:uuid:[0-9a-f-]+/, "x")
        |> String.split("\n\n")
        |> Enum.map(fn s -> String.trim(s) end)
        |> Enum.sort())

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

  test "RDF: a file that says nothing is told as such", %{ann: ann} do
    assert %{"nodes" => [], "say" => ["there is no statement in it"]} =
             Source.RDF.data(~s({"message": "Not Found"}), "a.json", terms(ann))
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

  @catalog """
  apiVersion: backstage.io/v1alpha1
  kind: System
  metadata: {name: bakery, description: Bakes and sells.}
  spec: {owner: group:default/bakers, domain: food}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Component
  metadata: {name: oven, title: The oven, tags: [hot]}
  spec: {type: service, lifecycle: production, owner: Bakers, system: bakery, providesApis: [heat], dependsOn: [resource:flour]}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Component
  metadata: {name: shop, description: Sells the bread.}
  spec: {type: website, owner: user:ida, consumesApis: [heat, "api:other/till"], subcomponentOf: oven}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Location
  metadata: {name: more}
  spec: {targets: [./more/*.yaml, https://example.org/x.yaml, ../outside.yaml, ./link.yaml]}
  """

  @more """
  apiVersion: backstage.io/v1alpha1
  kind: API
  metadata: {name: heat}
  spec: {type: openapi, owner: bakers, system: bakery}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Resource
  metadata: {name: flour}
  spec: {type: stock, owner: bakers}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Group
  metadata: {name: bakers}
  spec: {type: team, children: [night], members: [ida], profile: {displayName: The bakers}}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Group
  metadata: {name: night}
  spec: {type: team, children: []}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: User
  metadata: {name: ida}
  spec: {memberOf: [night]}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Domain
  metadata: {name: food}
  spec: {owner: bakers}
  ---
  apiVersion: backstage.io/v1alpha1
  kind: Template
  metadata: {name: t}
  """

  defp bakery do
    file = tmp("bakery/catalog-info.yaml", @catalog)
    dir = Path.dirname(file)
    File.mkdir_p!(Path.join(dir, "more"))
    File.write!(Path.join(dir, "more/a.yaml"), @more)
    # a file that is not below, and a link to it, are not read
    File.write!(Path.join(dir, "../outside.yaml"), "nonsense: [")
    File.ln_s!(Path.join(dir, "../outside.yaml"), Path.join(dir, "link.yaml"))
    file
  end

  test "a catalog: its entities and relations, by Backstage's names", %{ann: ann, board: b} do
    d = Source.Catalog.read([bakery()])
    assert d["origin"] == "catalog bakery"
    things = Map.new(d["nodes"], &{[&1["type"], &1["key"]], &1})
    assert map_size(things) == 9

    assert %{"name" => "The oven", "props" => %{"type" => "service", "lifecycle" => "production", "tags" => ["hot"]}} =
             things[["Component", "oven"]]

    assert %{"name" => "The bakers"} = things[["Group", "bakers"]]
    assert things[["Component", "shop"]]["props"] == %{"about" => "Sells the bread.", "type" => "website"}

    links = for %{"source" => [_, a], "relation" => r, "target" => [_, b]} <- d["edges"], do: {a, r, b}

    for link <- [
          {"oven", "provides_api", "heat"},
          {"shop", "consumes_api", "heat"},
          {"shop", "depends_on", "oven"},
          {"oven", "depends_on", "flour"},
          {"shop", "part_of", "oven"},
          {"oven", "part_of", "bakery"},
          {"bakery", "part_of", "food"},
          {"oven", "owned_by", "bakers"},
          {"shop", "owned_by", "ida"},
          {"night", "part_of", "bakers"},
          {"ida", "member_of", "bakers"},
          {"ida", "member_of", "night"},
          {"shop", "consumes_api", "other/till"}
        ],
        do: assert(link in links, inspect(link))

    said = Enum.join(d["say"], "\n")
    assert said =~ "a kind that is not read: 1 (Template)"
    assert said =~ "named but not described here (linked if the board has it): 1 (api:other/till)"
    assert said =~ "a target that is not a file below the first one's directory: 3"

    count = length(d["edges"]) - 1
    assert {:ok, %{"nodes" => 9, "edges" => ^count, "missing" => [["API", "other/till"]]}} = give(ann, b, d)
    assert {:ok, %{"nodes" => 0, "edges" => 0}} = give(ann, b, d)
  end

  test "a catalog read again takes back what it no longer says, and leaves what was there before", c do
    %{ann: ann, board: b, n: n} = c
    name = "anns#{n}"
    # as a script puts a component there from a map
    there = %{"type" => "Component", "key" => "oven", "name" => "The oven"}
    {:ok, _} = Graph.add(ann["id"], b, %{"origin" => "map", "nodes" => [there, thing("mine")]})
    file = bakery()
    assert load(ann["key"], name, ["catalog", file]) =~ "catalog: 9 things"

    File.write!(file, """
    apiVersion: backstage.io/v1alpha1
    kind: Component
    metadata: {name: shop}
    spec: {type: website, owner: user:ida}
    """)

    said = load(ann["key"], name, ["catalog", file, "bakery"])
    assert said =~ "gone, and forgotten: flour"
    {things, links} = board_of(ann, name)
    # the oven was there before the catalog was read: it stays
    assert Enum.sort(for {_, key, _, _, _} <- things, do: key) == ["mine", "oven", "shop"]
    assert links == []
  end

  test "a catalog that is broken or hostile is refused" do
    bomb =
      "a: &a [x, x, x, x, x, x, x, x, x]\n" <>
        Enum.map_join(Enum.zip(~w(b c d e f g h i), ~w(a b c d e f g h)), "", fn {k, was} ->
          "#{k}: &#{k}\n" <> String.duplicate("  - *#{was}\n", 9)
        end)

    for {text, why} <- [
          {bomb, "expands to more than"},
          {"a: [", "not YAML"},
          {"a: &a x\nb: [*a, *a]\n", "alias inside"},
          {"kind: Component\n", "not an entity"},
          {<<0xFF>>, "UTF-8"},
          {String.duplicate("#", 5_000_001), "larger than 5 MB"}
        ] do
      file = tmp("catalog-info.yaml", text)
      assert_raise RuntimeError, ~r/#{why}/, fn -> Source.Catalog.read([file]) end
    end

    assert_raise RuntimeError, ~r/no such file/, fn -> Source.Catalog.read(["/nonexistent"]) end

    # deep nesting ends, and tags that would make atoms make none
    deep = "a: " <> String.duplicate("[", 5_000) <> String.duplicate("]", 5_000)
    assert_raise RuntimeError, fn -> Source.Catalog.read([tmp("catalog-info.yaml", deep)]) end
    atoms = tmp("catalog-info.yaml", "apiVersion: backstage.io/v1alpha1\nkind: !!erl/atom never_an_atom_here\n")
    catch_error(Source.Catalog.read([atoms]))
    assert_raise ArgumentError, fn -> String.to_existing_atom("never_an_atom" <> "_here") end
  end

  test "BPMN: a process, its lanes, events, gateways, flows with their conditions, and data", %{ann: ann, board: b} do
    d = Source.BPMN.read(["test/fixtures/order.bpmn"])
    things = Map.new(d["nodes"], &{&1["key"], &1})
    assert %{"type" => "Process", "name" => "Bakery"} = things["order#baking"]
    assert %{"type" => "UserTask", "props" => %{"about" => "Ask when it is wanted."}} = things["order#take"]

    assert %{"type" => "BoundaryEvent", "props" => %{"event" => "timer", "interrupting" => false}} =
             things["order#late"]

    assert %{"type" => "DataObject", "name" => "Slip"} = things["order#slip"]
    refute things["order#slipRef"]
    assert map_size(things) == 12

    links = for %{"source" => [_, a], "relation" => r, "target" => [_, b]} <- d["edges"], do: {a, r, b}
    has = fn a, r, b -> {"order#" <> a, r, "order#" <> b} in links end
    assert has.("take", "part_of", "front") and has.("front", "part_of", "baking") and has.("heat", "part_of", "bake")
    assert has.("take", "data_output_association", "slip") and has.("heat", "data_input_association", "slip")
    assert has.("late", "attached_to", "bake") and has.("customer", "message_flow", "start")
    assert has.("bakery", "process_ref", "baking") and has.("stock", "sequence_flow", "bake")

    flow = fn a, b ->
      Enum.find(
        d["edges"],
        &(&1["source"] |> List.last() == "order#" <> a and &1["target"] |> List.last() == "order#" <> b)
      )
    end

    assert flow.("stock", "done")["props"]["condition"] == "${stock > 0}"
    assert flow.("stock", "bake")["props"]["default"]

    said = Enum.find(d["documents"], &(&1["uri"] == "order#baking"))["text"]
    assert said =~ "How an order is baked."
    assert said =~ "After In stock? comes Handed over, when ${stock > 0}."
    assert said =~ "After In stock? comes Bake, when nothing else holds."
    assert d["say"] == ["left out: 2 (text, textAnnotation)"]

    count = length(d["edges"])
    assert {:ok, %{"nodes" => 12, "edges" => ^count, "missing" => []}} = give(ann, b, d)
    assert {:ok, %{"nodes" => 0, "edges" => 0, "documents" => 0}} = give(ann, b, d)
  end

  test "BPMN read again takes back what the file no longer says; Latin-1 is read", c do
    %{ann: ann, n: n} = c
    name = "anns#{n}"
    text = File.read!("test/fixtures/order.bpmn")
    file = tmp("order.bpmn", text)
    assert load(ann["key"], name, ["bpmn", file]) =~ "12 things"

    less =
      text
      |> String.replace(~r/<bpmn:boundaryEvent.*?<\/bpmn:boundaryEvent>/s, "")
      |> String.replace(~r/<bpmn:conditionExpression>.*?<\/bpmn:conditionExpression>/, "")

    File.write!(file, less)
    assert load(ann["key"], name, ["bpmn", file]) =~ "gone, and forgotten: order#late"

    {:ok, [%{"props" => props}]} =
      DB.as(ann["id"], fn ->
        DB.all(
          "select e.props from graphboard.edge e join graphboard.node a on a.id = e.source join graphboard.node t on t.id = e.target join graphboard.board b on b.id = e.board where b.name = $1 and a.key = 'order#stock' and t.key = 'order#done'",
          [name]
        )
      end)

    assert props["condition"] == nil

    latin =
      "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><definitions xmlns=\"http://www.omg.org/spec/BPMN/20100524/MODEL\"><process id=\"p\" name=\"Caf" <>
        <<0xE9>> <> "\"/></definitions>"

    assert [%{"name" => "Café"}] = Source.BPMN.model(latin, "x")["nodes"]
  end

  test "BPMN that is broken or hostile is refused" do
    head = ~s(<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL">)

    for {text, why} <- [
          {~s(<?xml version="1.0"?><!DOCTYPE d [<!ENTITY a "aaaa"><!ENTITY b "&a;&a;">]>) <>
             head <> "&b;</definitions>", "DTD"},
          {~s(<!DOCTYPE d SYSTEM "file:///etc/passwd">) <> head <> "</definitions>", "DTD"},
          {head, "not XML"},
          {"<definitions/>", "not BPMN"},
          {head <> String.duplicate("<process>", 200) <> String.duplicate("</process>", 200) <> "</definitions>",
           "nested too deeply"},
          {head <> String.duplicate("<task/>", 50_001) <> "</definitions>", "more than 50000"},
          {<<0xFF, 0xFE, 0>>, "UTF-8"}
        ] do
      assert_raise RuntimeError, ~r/#{why}/, fn -> Source.BPMN.model(text, "x") end
    end
  end

  test "OpenAPI: the API, its operations, and what they take and give", %{ann: ann, board: b} do
    d = Source.OpenAPI.read(["test/fixtures/bakery.openapi.yaml", "oven"])
    things = Map.new(d["nodes"], &{&1["key"], &1})

    assert %{
             "type" => "API",
             "name" => "Oven service",
             "props" => %{"version" => "2.1", "url" => "http://127.0.0.1:9000"}
           } = things["oven"]

    assert Enum.sort(Map.keys(things)) ==
             ["oven", "oven#DELETE /loaves/{id}", "oven#GET /loaves", "oven#Loaf", "oven#NewLoaf", "oven#POST /loaves"]

    assert %{"name" => "listLoaves", "props" => %{"parameters" => ["oven (query)"], "gives" => ["200: array of Loaf"]}} =
             things["oven#GET /loaves"]

    assert %{"props" => %{"deprecated" => true, "parameters" => ["id (path, required)"]}} =
             things["oven#DELETE /loaves/{id}"]

    assert things["oven#Loaf"]["props"] == %{"about" => "A loaf of bread", "fields" => ["flour", "weight", "baked"]}

    links = for %{"source" => [_, a], "relation" => r, "target" => [_, c]} <- d["edges"], do: {a, r, c}
    assert {"oven#GET /loaves", "response", "oven#Loaf"} in links
    assert {"oven#POST /loaves", "request_body", "oven#NewLoaf"} in links
    assert {"oven#POST /loaves", "part_of", "oven"} in links

    assert hd(d["documents"])["text"] =~
             "It can:\n- GET /loaves: What is in the oven\n- POST /loaves: Put a loaf in\n- DELETE /loaves/{id}: takeOut"

    assert d["say"] == ["not followed, a reference to outside the file: 1 (https://example.org/x.yaml#/Gone)"]

    assert {:ok, %{"nodes" => 6, "missing" => []}} = give(ann, b, d)
    assert {:ok, %{"nodes" => 0, "edges" => 0, "documents" => 0}} = give(ann, b, d)
  end

  @hopper %{
    "version" => 1,
    "system" => %{"name" => "oven"},
    "topics" => [%{"name" => "heat", "question" => "Does less heat do?"}],
    "goals" => [%{"name" => "fast", "says" => "in ten minutes", "weight" => 3}],
    "papers" => [
      %{
        "id" => "2611.1",
        "title" => "Less Heat",
        "url" => "https://arxiv.org/abs/2611.1",
        "status" => "read",
        "topics" => ["heat", "gone"]
      },
      %{"id" => "2611.2", "title" => "Unread", "url" => "javascript:alert(1)", "topics" => 7},
      "not a paper"
    ],
    "claims" => [
      %{
        "name" => "less",
        "paper" => "2611.1",
        "statement" => "Half the heat bakes as well.",
        "quote" => "half was as good",
        "quote_checked" => true,
        "chance" => 0.4,
        "worth" => 0.5,
        "serves" => [
          %{"goal" => "fast", "by" => "some", "because" => "it heats up sooner"},
          %{"goal" => "unknown", "by" => "much"}
        ],
        "state" => "held here",
        "tests" => ["paper-less", "gone"]
      },
      %{"name" => "lost", "paper" => "nowhere", "statement" => "Of no paper."}
    ],
    "tests" => [
      %{
        "name" => "paper-less",
        "part" => "door",
        "change" => "half the heat",
        "chance" => 0.4,
        "hours" => 7,
        "state" => "merged",
        "result" => %{"gain" => 0.3, "from" => 0.2, "to" => 0.4}
      }
    ]
  }

  test "research: a claim with its paper, the goal it serves and what came of trying it", %{ann: ann, board: b, n: n} do
    d = @hopper |> JSON.encode!() |> Source.Research.model()
    things = Map.new(d["nodes"], &{&1["key"], &1})

    assert Enum.sort(Map.keys(things)) ==
             [
               "arXiv:2611.1",
               "arXiv:2611.2",
               "oven#claim:less",
               "oven#goal:fast",
               "oven#question:heat",
               "oven#trial:paper-less"
             ]

    assert %{"State" => "held here", "Chance" => 0.4, "Worth" => 0.5} = things["oven#claim:less"]["props"]
    assert %{"Hours" => 7, "Gain" => 0.3, "Part" => "door"} = things["oven#trial:paper-less"]["props"]
    refute things["arXiv:2611.2"]["props"]["url"]

    links = for %{"source" => [_, a], "relation" => r, "target" => [_, c]} <- d["edges"], do: {a, r, c}

    assert Enum.sort(links) ==
             [
               {"arXiv:2611.1", "about", "oven#question:heat"},
               {"oven#claim:less", "serves", "oven#goal:fast"},
               {"oven#claim:less", "stated_in", "arXiv:2611.1"},
               {"oven#claim:less", "tried_by", "oven#trial:paper-less"}
             ]

    assert [%{"text" => text, "title" => "Less Heat"}] = d["documents"]
    assert text =~ "Half the heat bakes as well.\n\nIn the paper's words: \"half was as good\"\n\nHere: held here."
    assert {:ok, %{"nodes" => 6, "edges" => 4, "documents" => 1, "missing" => []}} = give(ann, b, d)
    assert {:ok, %{"nodes" => 0, "edges" => 0, "documents" => 0}} = give(ann, b, d)

    # another system that read the same paper shares it; a claim that is gone from the list is forgotten, and the paper stays
    file = tmp("hopper.json", JSON.encode!(@hopper))
    assert load(ann["key"], "anns#{n}", ["research", file, "kiln"]) =~ "4 things"
    File.write!(file, JSON.encode!(%{@hopper | "claims" => []}))
    assert load(ann["key"], "anns#{n}", ["research", file, "kiln"]) =~ "gone, and forgotten: kiln#claim:less"

    for bad <- ["[", ~s({"version": 2})],
        do: assert_raise(RuntimeError, ~r/not a hopper.json/, fn -> Source.Research.model(bad) end)
  end

  test "OpenAPI read again takes back an operation that is gone; what is not OpenAPI 3 is refused", c do
    %{ann: ann, n: n} = c
    name = "anns#{n}"
    text = File.read!("test/fixtures/bakery.openapi.yaml")
    file = tmp("oven.yaml", text)
    assert load(ann["key"], name, ["openapi", file]) =~ "6 things"
    [before, rest] = String.split(text, "  /loaves/{id}:")
    [_, components] = String.split(rest, "components:")
    File.write!(file, before <> "components:" <> components)
    assert load(ann["key"], name, ["openapi", file]) =~ "gone, and forgotten: oven#DELETE /loaves/{id}"

    for {bad, why} <- [
          {~s({"swagger": "2.0", "paths": {}}), "not OpenAPI 3"},
          {"[1, 2]", "not OpenAPI 3"},
          {"{", "not JSON"},
          {"openapi: [", "not YAML"}
        ] do
      assert_raise RuntimeError, ~r/#{why}/, fn -> Source.OpenAPI.model(bad, "x") end
    end

    # a reference that goes in a circle ends, and what is not shaped as it should be is passed over
    odd =
      ~s({"openapi": "3.1.0", "info": 3, "paths": {"/a": {"get": {"parameters": [{"$ref": "#/x"}], "responses": [1]}}}, "x": {"$ref": "#/x"}})

    assert [%{"type" => "API"}, %{"type" => "Operation"}] = Source.OpenAPI.model(odd, "x")["nodes"]
  end
end

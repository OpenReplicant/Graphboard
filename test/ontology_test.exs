defmodule Graphboard.OntologyTest do
  use Graphboard.Case, async: true
  import Phoenix.ConnTest
  import Plug.Conn
  alias Graphboard.{Ontology, Vocabulary}
  alias Graphboard.Ontology.Export
  alias Graphboard.RDF
  @endpoint Graphboard.Web.Endpoint

  setup %{n: n} do
    file = "fleet.ttl" |> fixture() |> String.replace("@N@", "#{n}")
    %{fleet: file, given: %{"file" => file, "vocabulary" => "fleet#{n}"}, ns: "http://example.org/fleet#{n}#"}
  end

  defp fixture(name), do: File.read!(Path.join([__DIR__, "fixtures", name]))
  defp read!(by, given), do: by |> Ontology.read(given) |> then(fn {:ok, onto} -> onto end)
  defp preview!(by, given), do: by |> Ontology.preview(read!(by, given)) |> then(fn {:ok, p} -> p end)
  defp term(preview, local), do: Enum.find(preview["terms"], &(&1["local"] == local))

  defp kinds(by, vocabulary),
    do: by |> Ontology.terms(vocabulary) |> then(fn {:ok, t} -> Map.new(t, &{&1["name"], &1}) end)

  test "only an admin reads, takes and removes", %{ann: ann, owner: owner, given: given, n: n} do
    assert {:error, :forbidden} = Ontology.read(ann["id"], given)
    onto = read!(owner, given)
    assert {:error, :forbidden} = Ontology.preview(ann["id"], onto)
    assert {:error, :forbidden} = Ontology.take(ann["id"], onto, [hd(onto["terms"])["iri"]])
    assert {:error, :forbidden} = Ontology.remove(ann["id"], "fleet#{n}")
    assert {:error, :forbidden} = Ontology.search(ann["id"], "lov", "x")
  end

  test "a preview says what each term would be, and takes nothing", %{owner: owner, given: given, ns: ns, n: n} do
    p = preview!(owner, given)
    assert p["iri"] == "http://example.org/fleet#{n}"
    assert p["version"] == "1"
    assert p["licence"] == "https://creativecommons.org/publicdomain/zero/1.0/"
    assert p["left_out"]["value properties"] == 1
    assert p["differs"] == nil

    assert %{"kind" => "thing", "status" => "new", "label" => "Vehicle", "parents" => []} = term(p, "Vehicle#{n}")
    assert %{"parents" => [parent]} = term(p, "Van#{n}")
    assert parent == ns <> "Vehicle#{n}"
    assert %{"status" => "clash", "name" => name, "wanted" => "Port"} = term(p, "Port")
    assert name == "fleet#{n}_Port"
    assert %{"status" => "existing", "name" => "Concept", "of" => "concepts"} = term(p, "Concept")
    # the kind has its IRI under another name: it is said, and it is not taken to be that kind unasked
    assert %{"status" => "new", "name" => "PartUsage", "same_iri" => "Part"} = term(p, "PartUsage")
    assert %{"kind" => "link", "sources" => [_], "targets" => [_, _]} = term(p, "parkedAt#{n}")
    assert %{"targets" => [], "transitive" => true} = term(p, "behind#{n}")
    # its own term has the plain name, and the other's comes after
    assert %{"name" => "Depot" <> _, "status" => "new"} = Enum.find(p["terms"], &(&1["iri"] == ns <> "Depot#{n}"))
    assert %{"status" => "clash"} = Enum.find(p["terms"], &(&1["iri"] == "http://aaa.example/Depot#{n}"))
    assert {:error, :not_found} = Ontology.terms(owner, "fleet#{n}")
  end

  test "what is chosen is taken with what it needs, and nothing that was there is changed", context do
    %{owner: owner, ann: ann, board: b, given: given, ns: ns, n: n} = context
    onto = read!(owner, given)
    van = "Van#{n}"

    assert {:error, "no term was chosen"} = Ontology.take(owner, onto, [])
    assert {:error, "there is no kind urn:x in it" <> _} = Ontology.take(owner, onto, ["urn:x"])

    part = "https://www.omg.org/spec/SysML#PartUsage"
    iris = [ns <> "parkedAt#{n}", ns <> van, ns <> "Port", "http://www.w3.org/2004/02/skos/core#Concept", part]
    assert {:ok, taken} = Ontology.take(owner, onto, iris, %{part => "Part"})

    # Van needs its wider kind; parkedAt has its domain by that, and no kind of its range was chosen, so both come along
    assert Enum.sort(taken["added"]) ==
             Enum.sort(["Depot#{n}", "Van#{n}", "Vehicle#{n}", "Yard#{n}", "fleet#{n}_Port", "parkedAt#{n}"])

    assert Enum.sort_by(taken["used"], & &1["name"]) == [
             %{"name" => "Concept", "of" => "concepts"},
             %{"name" => "Part", "of" => "systems"}
           ]

    assert taken["renamed"] == [%{"wanted" => "Port", "name" => "fleet#{n}_Port"}]

    kinds = kinds(owner, "fleet#{n}")
    assert kinds[van]["parent"] == "Vehicle#{n}"
    assert kinds["Vehicle#{n}"]["iri"] == ns <> "Vehicle#{n}"
    assert kinds["parkedAt#{n}"]["ends"] == [["Vehicle#{n}", "Depot#{n}"], ["Vehicle#{n}", "Yard#{n}"]]
    refute kinds["Part"]

    assert %{"vocabulary" => "systems", "about" => "something that a system is made of"} =
             kinds(owner, "systems")["Part"]

    assert %{"vocabulary" => "systems", "about" => "where something goes into a part or comes out"} =
             kinds(owner, "systems")["Port"]

    {:ok, all} = Vocabulary.list(ann["id"])
    v = Enum.find(all, &(&1["name"] == "fleet#{n}"))
    assert %{"builtin" => false, "version" => "1", "hash" => hash, "taken_at" => %DateTime{}} = v
    assert v["iri"] == "http://example.org/fleet#{n}"
    assert v["licence"] =~ "zero"
    assert hash == Base.encode16(:crypto.hash(:sha256, context.fleet), case: :lower)

    # the kinds are kinds as any other: what makes no sense is refused
    add = fn to ->
      Graph.add(ann["id"], b, %{
        "nodes" => [%{"type" => van, "key" => "v"}, %{"type" => to, "key" => "t"}],
        "edges" => [%{"source" => [van, "v"], "relation" => "parkedAt#{n}", "target" => [to, "t"]}]
      })
    end

    assert {:ok, %{"edges" => 1}} = add.("Yard#{n}")
    assert {:error, why} = add.("Thing")
    assert why =~ "does not go from"

    # in use, so it stays
    assert {:error, why} = Ontology.remove(owner, "fleet#{n}")
    assert why =~ "things or links are of its kinds"
  end

  test "a name may be chosen, or the kind that has the same IRI, and no other", %{
    owner: owner,
    given: given,
    ns: ns,
    n: n
  } do
    onto = read!(owner, given)
    port = ns <> "Port"
    part = "https://www.omg.org/spec/SysML#PartUsage"

    assert {:error, "Port is there already, and means something else"} =
             Ontology.take(owner, onto, [port], %{port => "Port"})

    assert {:error, "a term's name is of letters" <> _} = Ontology.take(owner, onto, [port], %{port => "a b<"})

    assert {:ok, %{"added" => added}} =
             Ontology.take(owner, onto, [port, part], %{port => "Harbour#{n}", part => "PartUsage#{n}"})

    assert Enum.sort(added) == ["Harbour#{n}", "PartUsage#{n}"]
  end

  test "a newer file shows what differs first, and then brings it up to date", %{
    owner: owner,
    given: given,
    fleet: file,
    ns: ns,
    n: n
  } do
    {:ok, _} = Ontology.take(owner, read!(owner, given), [ns <> "Van#{n}", ns <> "Depot#{n}", ns <> "behind#{n}"])

    newer =
      file
      |> String.replace(~s(versionInfo "1"), ~s(versionInfo "2"))
      |> String.replace("rdfs:subClassOf :Vehicle#{n} , [ a owl:Restriction ] ; ", "")
      |> String.replace(":Depot#{n} a owl:Class .", "")
      |> String.replace(~s(rdfs:label "Van"), ~s(rdfs:comment "a box on wheels"))

    # its name is its own: under another one asked for, it is still the same vocabulary
    p = preview!(owner, %{"file" => newer, "vocabulary" => "another"})
    assert p["vocabulary"] == "fleet#{n}"

    assert %{"changed" => [%{"name" => "Van" <> _, "what" => what}], "gone" => ["Depot" <> _], "new" => new} =
             p["differs"]

    assert what == ["about", "wider kind (Vehicle#{n} to none)"]
    assert new > 0
    assert kinds(owner, "fleet#{n}")["Van#{n}"]["about"] == ""

    assert {:ok, %{"added" => [], "updated" => updated}} = Ontology.take(owner, read!(owner, %{"file" => newer}), [])
    assert "Van#{n}" in updated
    kinds = kinds(owner, "fleet#{n}")
    assert %{"about" => "a box on wheels", "parent" => nil} = kinds["Van#{n}"]
    # what the file no longer has stays
    assert kinds["Depot#{n}"]
    {:ok, all} = Vocabulary.list(owner)
    assert Enum.find(all, &(&1["name"] == "fleet#{n}"))["version"] == "2"
  end

  test "a kind that the admin named stays the one that was meant", %{owner: owner, given: given, ns: ns, n: n} do
    onto = read!(owner, given)
    part = "https://www.omg.org/spec/SysML#PartUsage"
    {:ok, _} = Ontology.take(owner, onto, [ns <> "Wheel#{n}", ns <> "madeFrom#{n}", part], %{part => "Part"})
    assert %{"parent" => "Part"} = kinds(owner, "fleet#{n}")["Wheel#{n}"]
    # Decision has the IRI of prov:Entity, which is wider: the link joins anything, not a Decision
    assert kinds(owner, "fleet#{n}")["madeFrom#{n}"]["ends"] == [["Wheel#{n}", nil]]

    assert {:ok, %{"added" => []}} = Ontology.take(owner, onto, [])
    assert %{"parent" => "Part"} = kinds(owner, "fleet#{n}")["Wheel#{n}"]
    assert preview!(owner, given)["differs"]["changed"] == []
  end

  test "what nothing uses is taken out; what came with Graphboard stays", %{
    owner: owner,
    ann: ann,
    given: given,
    ns: ns,
    n: n
  } do
    {:ok, _} = Ontology.take(owner, read!(owner, given), [ns <> "parkedAt#{n}"])
    {:ok, :ok} = Vocabulary.keep(ann["id"], "anns#{n}", ["fleet#{n}"])
    assert {:error, why} = Ontology.remove(owner, "fleet#{n}")
    assert why =~ "the board anns#{n} keeps to it"

    {:ok, :ok} = Vocabulary.keep(ann["id"], "anns#{n}", [])
    assert {:ok, :ok} = Ontology.remove(owner, "fleet#{n}")
    assert {:error, :not_found} = Ontology.terms(owner, "fleet#{n}")
    assert {:error, :not_found} = Ontology.remove(owner, "fleet#{n}")
    assert {:error, "systems came with Graphboard, and stays"} = Ontology.remove(owner, "systems")
  end

  test "a vocabulary as Turtle, read again", %{owner: owner, ann: ann, given: given, ns: ns, n: n} do
    {:ok, _} = Ontology.take(owner, read!(owner, given), [ns <> "parkedAt#{n}", ns <> "Van#{n}"])
    {:ok, text} = Export.vocabulary(ann["id"], "fleet#{n}")
    {:ok, triples} = RDF.read(text, format: "turtle")
    assert {ns <> "Van#{n}", "http://www.w3.org/2000/01/rdf-schema#subClassOf", ns <> "Vehicle#{n}"} in triples

    # it says the same when it is read as an ontology
    model = Graphboard.Ontology.Model.of(triples)
    parked = Enum.find(model["terms"], &(&1["local"] == "parkedAt#{n}"))
    assert parked["sources"] == [ns <> "Vehicle#{n}"]
    assert Enum.sort(parked["targets"]) == [ns <> "Depot#{n}", ns <> "Yard#{n}"]

    assert {:error, :not_found} = Export.vocabulary(ann["id"], "nope")
  end

  test "a kind that only roughly fits a term is said to be near it, one that means the same is it", %{
    ann: ann,
    board: b,
    n: n
  } do
    skos = "http://www.w3.org/2004/02/skos/core#"
    prov = "http://www.w3.org/ns/prov#"
    part_of = "http://purl.org/dc/terms/isPartOf"
    urn = &("urn:graphboard:term:" <> &1)
    type = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type"

    read = fn name ->
      {:ok, text} = Export.vocabulary(ann["id"], name)
      {:ok, triples} = RDF.read(text, format: "turtle")
      triples
    end

    work = read.("work")
    assert {urn.("Decision"), skos <> "broadMatch", prov <> "Entity"} in work
    assert {urn.("changes"), skos <> "closeMatch", prov <> "generated"} in work
    # Project is doap:Project
    assert {"http://usefulinc.com/ns/doap#Project", type, "http://www.w3.org/2002/07/owl#Class"} in work
    refute Enum.any?(work, &match?({"urn:graphboard:term:Project", _, _}, &1))
    # nothing is said of the publisher's term that they do not say: here `part_of` is followed all the way
    common = read.("common")
    assert {part_of, "http://www.w3.org/2000/01/rdf-schema#label", {:literal, "part_of", nil, nil}} in common
    refute {part_of, type, "http://www.w3.org/2002/07/owl#TransitiveProperty"} in common

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [
          %{"type" => "Person", "key" => "p", "name" => "p"},
          %{"type" => "Decision", "key" => "d", "name" => "d"}
        ]
      })

    {:ok, text} = Export.board(ann["id"], "anns#{n}")
    {:ok, triples} = RDF.read(text, format: "turtle")
    assert Enum.any?(triples, &match?({_, ^type, "http://xmlns.com/foaf/0.1/Person"}, &1))
    assert Enum.any?(triples, &match?({_, ^type, "urn:graphboard:term:Decision"}, &1))
  end

  test "a share-alike licence is said in the file, and only there", %{owner: owner, ann: ann, n: n} do
    ns = "http://example.org/shared#{n}#"

    file = """
    @prefix owl: <http://www.w3.org/2002/07/owl#> .
    @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
    @prefix dc: <http://purl.org/dc/terms/> .
    <#{ns}> a owl:Ontology ; dc:license "CC BY-SA 3.0" .
    <#{ns}Kite#{n}> a owl:Class ; rdfs:comment "it flies" .
    """

    {:ok, _} = Ontology.take(owner, read!(owner, %{"file" => file, "vocabulary" => "kites#{n}"}), [ns <> "Kite#{n}"])
    {:ok, text} = Export.vocabulary(ann["id"], "kites#{n}")
    assert text =~ "# The descriptions (rdfs:comment) of the terms here are from #{ns}, under CC BY-SA 3.0"
    {:ok, triples} = RDF.read(text, format: "turtle")
    assert {ns, "http://purl.org/dc/terms/license", "https://creativecommons.org/licenses/by-sa/3.0/"} in triples

    assert Enum.any?(
             triples,
             &match?({^ns, "http://purl.org/dc/terms/rights", {:literal, "The descriptions" <> _, _, _}}, &1)
           )

    {:ok, plain} = Export.vocabulary(ann["id"], "work")
    refute plain =~ "share-alike"

    # the catalog knows it of an ontology whose file does not say
    assert Export.share_alike(%{
             "taken_at" => DateTime.utc_now(),
             "licence" => "not stated",
             "iri" => "https://schema.org/"
           }) ==
             "CC BY-SA 3.0"

    refute Export.share_alike(%{"taken_at" => DateTime.utc_now(), "licence" => "CC BY 4.0", "iri" => ns})
  end

  test "a board as Turtle holds only what the caller may read", %{ann: ann, bob: bob, board: b, bobs: bobs, n: n} do
    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "nodes" => [thing("oak#{n}", %{"props" => %{"labels" => ["tree"], "height" => 3}}), thing("elm#{n}")],
        "edges" => [link("oak#{n}", "depends_on", "elm#{n}")]
      })

    {:ok, _} = Graph.add(bob["id"], bobs, %{"nodes" => [thing("secret#{n}")]})
    Access.grant(ann["id"], "anns#{n}", bob["name"], "read")
    # a link of ann's board to a thing of bob's, which ann may read and then no longer
    Access.grant(bob["id"], "bobs#{n}", ann["name"], "read")

    {:ok, _} =
      Graph.add(ann["id"], b, %{
        "edges" => [
          %{"source" => id(ann, b, "oak#{n}"), "relation" => "about", "target" => id(bob, bobs, "secret#{n}")}
        ]
      })

    secret = "urn:uuid:" <> id(bob, bobs, "secret#{n}")
    {:ok, text} = Export.board(ann["id"], "anns#{n}")
    {:ok, triples} = RDF.read(text, format: "turtle")
    oak = "urn:uuid:" <> id(ann, b, "oak#{n}")
    assert {oak, "http://www.w3.org/2004/02/skos/core#altLabel", {:literal, "tree", nil, nil}} in triples
    assert Enum.any?(triples, &match?({^oak, "http://purl.org/dc/terms/requires", _}, &1))
    assert Enum.any?(triples, &match?({^oak, "https://schema.org/about", ^secret}, &1))

    Access.grant(bob["id"], "bobs#{n}", ann["name"], nil)
    {:ok, text} = Export.board(ann["id"], "anns#{n}")
    refute text =~ secret
    assert {:error, :not_found} = Export.board(bob["id"], "nope")
    assert {:error, :not_found} = Export.board(ann["id"], "bobs#{n}")
  end

  test "the same over the API", %{ann: ann, owner: owner, fleet: file, ns: ns, n: n} do
    {:ok, keyed} = Access.principal(owner, "admin#{n}", "person")

    {:ok, _} =
      DB.as(owner, fn ->
        DB.all("update graphboard.principal set admin = true where id = $1::text::uuid", [keyed["id"]])
      end)

    call = fn who, method, path, body ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> who["key"])
      |> put_req_header("content-type", "application/json")
      |> dispatch(@endpoint, method, path, body && JSON.encode!(body))
    end

    given = %{"file" => file, "vocabulary" => "fleet#{n}"}
    assert call.(ann, :post, "/api/ontologies/preview", given).status == 403
    preview = call.(keyed, :post, "/api/ontologies/preview", given)
    assert %{"hash" => hash, "terms" => [_ | _]} = JSON.decode!(preview.resp_body)

    take = Map.merge(given, %{"terms" => [ns <> "Van#{n}"], "hash" => hash})
    assert call.(keyed, :post, "/api/ontologies/take", %{take | "hash" => "other"}).status == 400
    assert call.(keyed, :post, "/api/ontologies/take", take).status == 200

    assert [_ | _] = JSON.decode!(call.(ann, :get, "/api/vocabularies/fleet#{n}", nil).resp_body)
    turtle = call.(ann, :get, "/api/vocabularies/fleet#{n}/turtle", nil)
    assert get_resp_header(turtle, "content-type") == ["text/turtle; charset=utf-8"]
    assert turtle.resp_body =~ "Van#{n}"
    assert call.(ann, :get, "/api/boards/anns#{n}/turtle", nil).status == 200
    assert call.(ann, :get, "/api/boards/bobs#{n}/turtle", nil).status == 404

    catalog = JSON.decode!(call.(ann, :get, "/api/ontologies?q=provenance", nil).resp_body)
    assert [%{"name" => "prov", "taken" => _}] = catalog["ontologies"]

    assert call.(ann, :delete, "/api/vocabularies/fleet#{n}", nil).status == 403
    assert call.(keyed, :delete, "/api/vocabularies/fleet#{n}", nil).status == 200
  end

  test "each entry of the catalog says what it is, under which licence, and is fetched over https" do
    %{"ontologies" => ontologies, "repositories" => repositories} = Ontology.catalog()
    names = Enum.map(ontologies ++ repositories, & &1["name"])
    assert names == Enum.uniq(names)

    for e <- ontologies do
      for key <- ~w(name title about topic namespace home address format licence version publisher),
          do: assert(is_binary(e[key]) and e[key] != "", "#{e["name"]}: #{key}")

      assert e["name"] =~ ~r/\A[a-z0-9]+\z/
      assert "https://" <> _ = e["address"]
      assert e["format"] in ["turtle", "xml"]
    end

    for e <- repositories, key <- ~w(name title about topic home licence publisher), do: assert(e[key] != nil)
  end

  test "an ontology of the catalog is read from its address", %{owner: owner} do
    opts = [
      resolve: fn _ -> [{8, 8, 8, 8}] end,
      request: fn _, uri, _, _ ->
        assert URI.to_string(uri) == "https://www.w3.org/ns/prov-o.ttl"

        {:ok, 200, %{},
         "@prefix owl: <http://www.w3.org/2002/07/owl#> . <http://www.w3.org/ns/prov#Plan> a owl:Class ."}
      end
    ]

    assert {:ok, onto} = Ontology.read(owner, %{"name" => "prov"}, opts)

    assert %{"vocabulary" => "prov", "iri" => "http://www.w3.org/ns/prov#", "licence" => "W3C document use rules"} =
             onto

    assert {:error, "the catalog has no ontology of that name"} = Ontology.read(owner, %{"name" => "none"})
    assert {:error, "say which" <> _} = Ontology.read(owner, %{})
  end
end

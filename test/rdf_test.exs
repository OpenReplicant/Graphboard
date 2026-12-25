defmodule Graphboard.RDFTest do
  use ExUnit.Case, async: true
  alias Graphboard.RDF

  @rdf "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

  defp read!(text, opts \\ []) do
    {:ok, triples} = RDF.read(text, opts)
    triples
  end

  test "Turtle: prefixes, lists of predicates and objects, texts, blank nodes and lists" do
    text = ~S'''
    @prefix : <http://e.org/v#> .
    PREFIX ex: <http://e.org/>
    @base <http://e.org/base/> .
    :a a :Thing ; :label "one"@en, """two "quoted" lines
    here""" ; # said twice
      :n 1, -2.5, 3e4, true ; :at <x> ; :typed "5"^^ex:int ; :l ( :b "c\u00e9\n" ) ; .
    [ :p [ :q ex:o.x ] ] .
    _:b1 :p _:b1 .
    '''

    triples = read!(text)
    of = fn p -> for {"http://e.org/v#a", ^p, o} <- triples, do: o end
    assert of.(@rdf <> "type") == ["http://e.org/v#Thing"]

    assert of.("http://e.org/v#label") == [
             {:literal, "one", "en", nil},
             {:literal, "two \"quoted\" lines\nhere", nil, nil}
           ]

    assert Enum.map(of.("http://e.org/v#n"), &elem(&1, 1)) == ["1", "-2.5", "3e4", "true"]
    assert of.("http://e.org/v#at") == ["http://e.org/base/x"]
    assert of.("http://e.org/v#typed") == [{:literal, "5", nil, "http://e.org/int"}]
    assert {_, _, {:literal, "cé\n", nil, nil}} = Enum.find(triples, &match?({_, _, {:literal, "cé" <> _, _, _}}, &1))
    assert Enum.any?(triples, &match?({{:blank, _}, "http://e.org/v#q", "http://e.org/o.x"}, &1))
    assert Enum.any?(triples, &match?({{:blank, "_b1"}, _, {:blank, "_b1"}}, &1))
  end

  test "Turtle that is wrong is said with its line, and there is a most" do
    assert {:error, why} = RDF.read("@prefix a: <http://a/> .\na:b a:c d:e .")
    assert why =~ "the prefix of `d:e` is not declared, in line 2"

    for bad <- ["<a> <b>", "<a> <b> \"open .", "<a> <b> <c>", "( <a>", "<a> <b> << <c> <d> <e> >> .", <<0xFF, 0xFE>>],
        do: assert({:error, _} = RDF.read(bad, format: "turtle"))

    assert {:error, why} = RDF.read(String.duplicate("<a:a> <a:b> <a:c> .\n", 4), most: 3)
    assert why =~ "more than 3 triples"
    assert {:error, why} = RDF.read("<a:a> <a:b> " <> String.duplicate("[ <a:b> ", 200))
    assert why =~ "nested too deeply"
  end

  test "RDF/XML: typed nodes, resources, nested nodes, collections and the file's own entities" do
    text = ~S'''
    <?xml version="1.0"?>
    <!DOCTYPE rdf:RDF [
      <!ENTITY v "http://e.org/v#">
      <!ENTITY secret SYSTEM "file:///etc/passwd">
      <!ENTITY twice "&v;&v;">
    ]>
    <rdf:RDF xmlns="&v;" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
             xmlns:rdfs="http://www.w3.org/2000/01/rdf-schema#" xml:base="http://e.org/v">
      <rdfs:Class rdf:ID="A" rdfs:label="a"/>
      <rdf:Description rdf:about="&v;B" xml:lang="en">
        <rdfs:comment>&secret; &twice; &amp; &#65;</rdfs:comment>
        <rdfs:domain><rdfs:Class><u rdf:parseType="Collection"><rdf:Description rdf:about="#A"/></u></rdfs:Class></rdfs:domain>
        <rdfs:range rdf:resource="#A"/>
      </rdf:Description>
    </rdf:RDF>
    '''

    triples = read!(text)
    assert {"http://e.org/v#A", @rdf <> "type", "http://www.w3.org/2000/01/rdf-schema#Class"} in triples
    assert {"http://e.org/v#B", "http://www.w3.org/2000/01/rdf-schema#range", "http://e.org/v#A"} in triples

    assert {_, _, {:literal, said, "en", nil}} =
             Enum.find(triples, &match?({"http://e.org/v#B", "http://www.w3.org/2000/01/rdf-schema#comment", _}, &1))

    assert said == "&secret; &twice; & A"
    assert Enum.any?(triples, &match?({_, @rdf <> "first", "http://e.org/v#A"}, &1))
    assert {:error, _} = RDF.read("<?xml version=\"1.0\"?><a><b></a>")
  end

  test "what is written is read again" do
    triples = [
      {"urn:x:a b>", @rdf <> "type", "http://www.w3.org/2002/07/owl#Class"},
      {"urn:x:c", "http://www.w3.org/2000/01/rdf-schema#label", {:literal, "a \"b\" \\ \n <script> \u0001", nil, nil}}
    ]

    [a, c] = triples |> RDF.write() |> read!() |> Enum.sort_by(&elem(&1, 0))
    assert elem(a, 0) == "urn:x:a b>"
    assert c == Enum.at(triples, 1)
  end
end

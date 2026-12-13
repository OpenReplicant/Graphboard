"""A board as the ontology Cognee grounds extraction in (Cognee's ontology slot: ONTOLOGY_FILE_PATH, rdflib resolver).

    python -m graphboard_cognee.ontology BOARD OUT.owl

Cognee's resolver knows a class only by `rdf:type owl:Class`, an individual only by its type being one of those
classes, and both by the end of their IRI, lower-cased with spaces as underscores (RDFLibOntologyResolver._uri_to_key).
A board's own export (graph.ttl) has none of that: its items are `urn:graphboard:item:<id>` typed by vocabulary
terms. So this writes, for Cognee only:
  - each item type the board uses as an owl:Class named by the board's word, labelled, and equivalent to the
    adopted term when that is an IRI (schema:Person, org:Organization);
  - each item as an individual named by its title, labelled, with an rdfs:seeAlso back to its item IRI;
  - each link between items as an owl:ObjectProperty between the two individuals.
Fields and quotes stay on the board. ONTOLOGY_MODE=annotate (Cognee's default) enriches what is extracted;
strict drops extracted entities the ontology does not ground. A sealed board is refused, as by `export`.
"""
import re
import sys
from pathlib import Path
from urllib.parse import quote

BASE = "urn:graphboard:ontology#"


def name(text):
    """An IRI fragment Cognee keys as the words of the text, lower-cased, joined by underscores."""
    return quote("_".join(re.findall(r"[\w\-.]+", str(text))), safe="-_.")      # punctuation between words goes


def ontology(folder):
    import graph
    from rdflib import OWL, RDF, RDFS, Graph, Literal, Namespace, URIRef
    graph.unsealed(folder)
    data, nodes, edges = graph.load(folder)
    g, on = Graph(), Namespace(BASE)
    g.bind("gb", on)
    g.bind("owl", OWL)
    title = {}
    for n in nodes:
        cls = on[name(n["type"])]
        if (cls, RDF.type, OWL.Class) not in g:
            g.add((cls, RDF.type, OWL.Class))
            g.add((cls, RDFS.label, Literal(n["type"])))
            term = graph.iri(n["term"])
            if not term.startswith(graph.NS):
                g.add((cls, OWL.equivalentClass, URIRef(term)))
        ind = on[name(n["title"])]
        title[n["id"]] = ind
        g.add((ind, RDF.type, cls))
        g.add((ind, RDFS.label, Literal(n["title"])))
        g.add((ind, RDFS.seeAlso, URIRef(graph.item_iri(n["id"]))))
    for e in edges:
        if e["source"] in title and e["target"] in title:
            prop = on[name(e["relation"])]
            g.add((prop, RDF.type, OWL.ObjectProperty))
            g.add((title[e["source"]], prop, title[e["target"]]))
    return g


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 2:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))     # graph.py sits beside the package
    Path(argv[1]).write_text(ontology(argv[0]).serialize(format="xml"))
    return 0


if __name__ == "__main__":
    sys.exit(main())

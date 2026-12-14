"""Read named terms from local RDF graphs without following owl:imports."""
import json
from pathlib import Path
import sys

from rdflib import Graph, OWL, RDF, RDFS, URIRef, XSD


KINDS = {
    OWL.Class: "Class", RDFS.Class: "Class",
    OWL.ObjectProperty: "Property", OWL.DatatypeProperty: "Property",
    OWL.AnnotationProperty: "Property", RDF.Property: "Property",
    OWL.NamedIndividual: "Value",
}


def terms(path):
    data = path.read_bytes()
    fmt = "turtle" if path.suffix.lower() == ".ttl" or data.lstrip().startswith(
        (b"@prefix", b"@base", b"PREFIX", b"BASE")
    ) else "xml"
    graph = Graph().parse(data=data, format=fmt, publicID=path.as_uri())
    for subject, category in graph.subject_objects(RDF.type):
        if not isinstance(subject, URIRef) or str(subject).startswith(
            (str(OWL), str(RDF), str(RDFS), str(XSD))
        ):
            continue
        kind = KINDS.get(category)
        if kind is None and (category, RDF.type, OWL.Class) in graph:
            kind = "Value"
        if kind:
            name = str(subject).rsplit("#", 1)[-1].rsplit("/", 1)[-1]
            if name and not any(c in name for c in '"\\\r\n'):
                yield name, kind, path.name


if __name__ == "__main__":
    items = set()
    for arg in sys.argv[1:]:
        try:
            items.update(terms(Path(arg)))
        except Exception as exc:
            # One incomplete file should not hide terms from the others.
            print(f"{Path(arg).name}: {exc}", file=sys.stderr)
    print(json.dumps(sorted(items)))

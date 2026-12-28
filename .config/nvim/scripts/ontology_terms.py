"""Имена из локальных графов RDF без перехода по ссылкам owl:imports."""
import json
from pathlib import Path
import sys

from rdflib import Graph, OWL, RDF, RDFS, URIRef, XSD


# В автодополнении различаем классы, свойства и экземпляры по типу RDF.
KINDS = {
    OWL.Class: "Class", RDFS.Class: "Class",
    OWL.ObjectProperty: "Property", OWL.DatatypeProperty: "Property",
    OWL.AnnotationProperty: "Property", RDF.Property: "Property",
    OWL.NamedIndividual: "Value",
}
# Исключаем встроенные словари. Префиксы преобразуем один раз на весь запуск.
BUILTINS = tuple(map(str, (OWL, RDF, RDFS, XSD)))


def terms(path):
    """Извлекаем имена ресурсов, которые можно подставить в строку Jason или JaCaMo."""
    data = path.read_bytes()
    # В файлах .owl и .rdf сериализацию Turtle распознаём по директивам в начале.
    fmt = "turtle" if path.suffix.lower() == ".ttl" or data.lstrip().startswith(
        (b"@prefix", b"@base", b"PREFIX", b"BASE")
    ) else "xml"
    graph = Graph().parse(data=data, format=fmt, publicID=path.as_uri())
    for subject, category in graph.subject_objects(RDF.type):
        if not isinstance(subject, URIRef) or str(subject).startswith(BUILTINS):
            continue
        kind = KINDS.get(category)
        # Экземпляры классов могут быть объявлены без явного owl:NamedIndividual.
        if kind is None and (category, RDF.type, OWL.Class) in graph:
            kind = "Value"
        if kind:
            name = str(subject).rsplit("#", 1)[-1].rsplit("/", 1)[-1]
            if name and not any(c in name for c in '"\\\r\n'):
                yield name, kind, path.name


if __name__ == "__main__":
    # Отдаём Neovim один стабильный список без повторов для всех файлов проекта.
    items = set()
    for arg in sys.argv[1:]:
        try:
            items.update(terms(Path(arg)))
        except Exception as exc:
            # Ошибка одного незаконченного файла не должна скрывать подсказки остальных.
            print(f"{Path(arg).name}: {exc}", file=sys.stderr)
    print(json.dumps(sorted(items)))

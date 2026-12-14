"""Parse an OBO or Notation3 buffer for nvim-lint, without loading imports."""
from pathlib import Path
import sys


def main():
    source = sys.stdin.read()
    path = Path(sys.argv[1])
    if path.suffix.lower() == ".obo":
        import fastobo

        try:
            fastobo.loads(source, threads=1)
        except SyntaxError as error:
            print(f"{error.lineno or 1}:{error.offset or 1}: {error.msg}")
    else:
        from rdflib import Graph
        from rdflib.plugins.parsers.notation3 import BadSyntax

        try:
            Graph().parse(data=source, format="n3", publicID=path.as_uri())
        except BadSyntax as error:
            before = source[:error._i].rsplit("\n", 1)[-1]
            print(f"{error.lines + 1}:{len(before.encode('utf-8')) + 1}: {error._why}")
        except (ValueError, SyntaxError) as error:
            print(f"1:1: {str(error).splitlines()[0]}")


if __name__ == "__main__":
    main()

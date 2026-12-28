"""Разбор OBO и Notation3 для nvim-lint без загрузки импортируемых онтологий."""
from pathlib import Path
import sys


def main():
    """Парсим stdin и выводим координаты первой ошибки в формате nvim-lint."""
    source = sys.stdin.read()
    path = Path(sys.argv[1])
    # Импортируем только нужную библиотеку. Небольшие OBO проверяем в одном потоке.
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
            # Neovim измеряет столбец в байтах UTF-8, RDFLib возвращает индекс символа.
            start = source.rfind("\n", 0, error._i) + 1
            before = source[start:error._i]
            print(f"{error.lines + 1}:{len(before.encode('utf-8')) + 1}: {error._why}")
        except Exception as error:
            # RDFLib для некоторых ошибок (например, пустого имени переменной)
            # выбрасывает общий Exception без координат. Сохраняем сообщение в диагностике.
            message = str(error).strip().partition("\n")[0] or type(error).__name__
            print(f"1:1: {message}")


if __name__ == "__main__":
    main()

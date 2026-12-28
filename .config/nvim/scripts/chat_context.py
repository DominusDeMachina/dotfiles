"""Передаёт контекст Neovim в UserPromptSubmit для чатов в редакторе и Herdr."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def project_root(cwd):
    """Для сравнения с Neovim используем корень Git либо каталог, из которого открыт чат."""
    result = subprocess.run(
        ["git", "-C", cwd, "rev-parse", "--show-toplevel"],
        capture_output=True, text=True, timeout=1,
    )
    return str(Path(result.stdout.rstrip("\n") if result.returncode == 0 else cwd).resolve())


def addresses():
    """Сначала используем явный адрес чата. В Herdr первым проверяем последнее активное окно."""
    if os.environ.get("NVIM_CHAT_SERVER"):
        return [os.environ["NVIM_CHAT_SERVER"]]
    workspace = os.environ.get("HERDR_WORKSPACE_ID")
    if not workspace:
        return []
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    directory = cache / "nvim" / "herdr-chat" / hashlib.sha256(workspace.encode()).hexdigest()
    if not directory.is_dir():
        return []
    # При закрытии Neovim его файл может исчезнуть между чтением каталога и самого адреса.
    records = []
    for path in directory.iterdir():
        try:
            if path.name.isdigit():
                records.append((path.stat().st_mtime_ns, path.read_text().strip()))
        except (OSError, UnicodeError):
            continue
    return [address for _, address in sorted(records, reverse=True)]


def main():
    """Запрашиваем только указанный проект и вкладку с коротким тайм-аутом на каждый редактор."""
    # Не запускаем Git, если после аварийного выхода остались только устаревшие адреса.
    candidates = [address for address in addresses() if Path(address).is_socket()]
    if not candidates:
        return
    event = json.load(sys.stdin)
    root = project_root(event.get("cwd") or os.getcwd())
    tab = os.environ.get("NVIM_CHAT_TAB", "") if os.environ.get("NVIM_CHAT_SERVER") else ""
    # В строке Vimscript одинарную кавычку в пути экранируем удвоением.
    quoted_root = "'" + root.replace("'", "''") + "'"
    args = "[" + quoted_root + (", " + str(int(tab)) if tab else "") + "]"
    expr = """luaeval("require('chat_context').for_prompt(_A[1], _A[2])", """ + args + ")"
    for socket in candidates:
        try:
            result = subprocess.run(
                ["nvim", "--server", socket, "--remote-expr", expr],
                capture_output=True, text=True, timeout=1,
            )
            if result.returncode == 0:
                payload = json.loads(result.stdout)
                if payload.get("hookSpecificOutput"):
                    print(json.dumps(payload))
                    return
        except (OSError, ValueError, subprocess.TimeoutExpired):
            continue


# Ошибки редактора не должны прерывать отправку сообщения.
if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass

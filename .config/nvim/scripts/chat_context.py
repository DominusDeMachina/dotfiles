"""UserPromptSubmit hook for chats launched in Neovim or its Herdr workspace."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def project_root(cwd):
    result = subprocess.run(
        ["git", "-C", cwd, "rev-parse", "--show-toplevel"],
        capture_output=True, text=True, timeout=1,
    )
    return str(Path(result.stdout.rstrip("\n") if result.returncode == 0 else cwd).resolve())


def addresses():
    if os.environ.get("NVIM_CHAT_SERVER"):
        return [os.environ["NVIM_CHAT_SERVER"]]
    workspace = os.environ.get("HERDR_WORKSPACE_ID")
    if not workspace:
        return []
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    directory = cache / "nvim" / "herdr-chat" / hashlib.sha256(workspace.encode()).hexdigest()
    if not directory.is_dir():
        return []
    files = sorted(directory.iterdir(), key=lambda p: p.stat().st_mtime_ns, reverse=True)
    return [p.read_text().strip() for p in files if p.is_file()]


def main():
    candidates = addresses()
    if not candidates:
        return
    event = json.load(sys.stdin)
    root = project_root(event.get("cwd") or os.getcwd())
    tab = os.environ.get("NVIM_CHAT_TAB", "") if os.environ.get("NVIM_CHAT_SERVER") else ""
    # Vim single-quoted string literals escape a quote by doubling it.
    quoted_root = "'" + root.replace("'", "''") + "'"
    args = "[" + quoted_root + (", " + str(int(tab)) if tab else "") + "]"
    expr = """luaeval("require('chat_context').for_prompt(_A[1], _A[2])", """ + args + ")"
    for socket in candidates:
        if not Path(socket).is_socket():
            continue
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


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass

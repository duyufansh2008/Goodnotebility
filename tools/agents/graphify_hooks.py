"""Install optional, clone-local Graphify hooks for normal and linked worktrees."""

import argparse
from pathlib import Path
import shlex
import shutil
import subprocess
import sys

EVENTS = ("post-commit", "post-checkout", "post-merge", "post-rewrite")
MARKER = "#!/bin/sh\n# Goodnotebility local Graphify hook\n"
# Install a snapshot. A checkout must never run the incoming branch's installer.
HOOK = r'''
[ "${GRAPHIFY_SKIP_HOOK:-0}" != 1 ] || exit 0
case "${0##*/}" in
    post-checkout) [ "$3" = 1 ] || exit 0 ;;
    post-rewrite) [ "$1" = rebase ] || exit 0 ;;
esac
cd "$(git rev-parse --show-toplevel)" || exit 0
gitdir=$(git rev-parse --git-dir) || exit 0
[ ! -d "$gitdir/rebase-merge" ] && [ ! -d "$gitdir/rebase-apply" ] || exit 0
# Leave temporary detached checkouts and tracked or linked output alone.
git symbolic-ref -q HEAD >/dev/null || [ -f graphify-out/graph.json ] || exit 0
[ ! -L graphify-out ] && git check-ignore -q graphify-out/graph.json || exit 0
mkdir -p graphify-out || exit 0
export GRAPHIFY_OUT=graphify-out GRAPHIFY_NO_TIPS=1
export GRAPHIFY_MAX_WORKERS="${GRAPHIFY_MAX_WORKERS:-1}"
# Disconnect the worker from Git and the terminal. Graphify takes its own
# per-worktree lock and computes a fresh manifest diff under that lock.
"$python" -I -c '
import subprocess, sys
subprocess.Popen([sys.argv[1], "update", "."], stdin=subprocess.DEVNULL,
                 start_new_session=True)
' "$graphify" >>graphify-out/update.log 2>&1 || echo "Graphify could not start" >&2
exit 0
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "status", "uninstall"))
    action = parser.parse_args().action
    if subprocess.run(["git", "config", "--get", "core.hooksPath"],
                      stdout=subprocess.DEVNULL).returncode != 1:
        parser.error("Custom core.hooksPath detected. Keep the existing hook manager.")
    common = subprocess.check_output(["git", "rev-parse", "--git-common-dir"], text=True).strip()
    hooks = Path(common).resolve() / "hooks"
    if hooks.is_symlink():
        parser.error("Refusing to modify a linked hooks directory.")
    paths = [hooks / event for event in EVENTS]
    owned = [p for p in paths if not p.is_symlink() and p.is_file()
             and p.read_bytes().startswith(MARKER.encode())]
    if action == "uninstall":
        for p in owned:
            p.unlink()
        return
    if action == "status":
        for p in paths:
            print(p.name, "enabled" if p in owned and p.stat().st_mode & 0o111 else "not enabled")
        return
    binary = shutil.which("graphify")
    if not binary:
        parser.error("Install Graphify first and put graphify on PATH.")
    for p in paths:
        if p.is_symlink() or (p.exists() and p not in owned):
            parser.error(f"Preserving existing hook {p}. No changes made.")
    hooks.mkdir(exist_ok=True)
    script = (MARKER + "graphify=" + shlex.quote(str(Path(binary).absolute()))
              + "\npython=" + shlex.quote(sys.executable) + "\n" + HOOK)
    for p in paths:
        p.write_text(script, encoding="utf-8")
        p.chmod(0o755)


if __name__ == "__main__":
    main()

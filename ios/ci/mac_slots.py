"""Bound review builds to four stable slots on the single native runner."""
from pathlib import Path
import hashlib
import os
import shutil
import sys


def slot(ref):
    return int.from_bytes(hashlib.sha256(ref.encode()).digest()[:4], "big") % 4


def select(root, env):
    ref = env.get("GITHUB_HEAD_REF") or env.get("GITHUB_REF", "")
    if not ref or env.get("MILES_SERIAL") == "true":
        return root
    if ref.startswith("refs/heads/") and not env.get("GITHUB_HEAD_REF"):
        ref = ref.removeprefix("refs/heads/")
    if root.parent.name != "review" or shutil.disk_usage(root).free < 80 * 1024**3:
        return root
    path = root / ("slot-" + str(slot(ref)))
    if path.is_symlink():
        raise ValueError("indirect cache slot")
    path.mkdir(exist_ok=True)
    return path


if __name__ == "__main__":
    print(select(Path(sys.argv[1]), os.environ))

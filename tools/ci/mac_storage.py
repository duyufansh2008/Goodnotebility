"""Only the owning runner may inventory or reclaim its dormant review products."""
import os
from pathlib import Path
import shutil
import stat
import time

VOLUME = Path("/Volumes/CI-Storage")
GIB = 1024**3
IDLE = 72 * 3600
TARGET = 110


def allowed(env):
    op = env.get("OPERATION")
    if (env.get("GITHUB_ACTIONS") != "true" or env.get("RUNNER_OS") != "macOS"
            or env.get("RUNNER_ARCH") != "ARM64" or env.get("GITHUB_REPOSITORY_ID") != "1491332487"
            or env.get("GITHUB_REPOSITORY") != "duyufansh2008/Goodnotebility"
            or env.get("GITHUB_ACTOR") != "duyufansh2008" or env.get("GITHUB_TRIGGERING_ACTOR") != "duyufansh2008"):
        raise ValueError("unexpected runner or source")
    if op == "inspect":
        return False
    if (op == "reclaim" and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
            and env.get("GITHUB_REF") == "refs/heads/main" and env.get("GITHUB_RUN_ATTEMPT") == "1"):
        return True
    raise ValueError("only a first manual main dispatch can reclaim")


def measure(path, device):
    # No following links, crossing mounts or interpreting filenames as commands.
    if path.resolve(strict=True) != path or not path.is_dir():
        raise ValueError("indirect directory")
    size, latest = 0, 0
    pending = [path]
    while pending:
        child = pending.pop()
        meta = child.lstat()
        if meta.st_dev != device or meta.st_uid != os.getuid():
            raise ValueError("unexpected volume or owner")
        size += meta.st_blocks * 512
        latest = max(latest, meta.st_mtime)
        if stat.S_ISDIR(meta.st_mode):
            pending.extend(child.iterdir())
    return size, latest


def maintain(tool, reclaim, now, report):
    base = tool / "Goodnotebility/v1/review/Xcode-27C47"
    device = tool.stat().st_dev
    free = lambda: shutil.disk_usage(tool).free / GIB
    report(f"系统卷 {shutil.disk_usage(Path.home()).free/GIB:.1f} GiB，CI 卷 {free():.1f} GiB")
    candidates = []
    for slot in range(4):
        folder = base / f"slot-{slot}/simulator"
        for name in ("DerivedData/Build", "recheck-history"):
            path = folder / name
            if not path.exists():
                continue
            size, latest = measure(path, device)
            mark = folder / ".last-review-use"
            if mark.exists():
                latest = max(latest, mark.lstat().st_mtime)
            idle = now - latest
            report(f"评审槽 {slot} {name} 约 {size/GIB:.2f} GiB，最近写入距今 {idle/3600:.1f} 小时，"
                   + ("可回收" if idle >= IDLE else "保留"))
            if idle >= IDLE:
                candidates.append((latest, path))
    if not reclaim:
        report("仅盘点，统计含 APFS 共享块。")
        return
    if not shutil.rmtree.avoids_symlink_attacks:
        raise RuntimeError("fd-safe deletion unavailable")
    for latest, path in sorted(candidates):
        if free() >= TARGET:
            break
        # A job owns this runner's entire work slot. Recheck before removing only
        # its Build or diagnostic copies, never SourcePackages or the slot itself.
        if measure(path, device)[1] > latest:
            raise RuntimeError("cache changed since inventory")
        before = free()
        shutil.rmtree(path)
        report(f"已回收 {path.relative_to(base)}，CI 卷从 {before:.1f} 到 {free():.1f} GiB")
    report(f"完成后 CI 卷 {free():.1f} GiB")


def main():
    reclaim = allowed(os.environ)
    tool = Path(os.environ["RUNNER_TOOL_CACHE"]).resolve(strict=True)
    if (not os.path.ismount(VOLUME) or not tool.is_relative_to(VOLUME)
            or tool == VOLUME or tool.name != "_tool" or tool.stat().st_dev != VOLUME.stat().st_dev):
        raise ValueError("expected the runner tool cache on the CI volume")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as dest:
        def report(line):
            print(line, flush=True)
            print("- " + line, file=dest)
        maintain(tool, reclaim, time.time(), report)


if __name__ == "__main__":
    main()

"""Order only. Hints never add, omit or certify an XCTest method."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

from native_slot import ROOT
from offline_gate import oid
from xctest_sources import suite_name

UI = "MilesWriteUITests/"
PAPER_TEXT = UI + "SettingsNavigationTests/testCanvasTextCommitsAndUndoesFromPaper"
SHELF = UI + "HomeTests/testNativeDemoAndOpenLocalBoard"
METHOD = re.compile(r"^([ \t]*)(?:@\w+\s+)*func\s+(test\w+)\s*\(\s*\)")
HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
FAILED = re.compile(r"Test Case '-\[(MilesWriteUITests)\.(\w+) (test\w+)\]' failed \(")


def affected(suite, source, diff):
    # Use the current side of zero-context hunks, including zero-width deletions.
    # Each file with tests has exactly one owning suite in the inventory.
    spans = []
    for line in diff.splitlines():
        if match := HUNK.match(line):
            start, count = int(match[1]), int(match[2] or 1)
            spans.append((start, start + count - 1))
    lines = source.splitlines()
    selected = set()
    for first, line in enumerate(lines, 1):
        if not (method := METHOD.match(line)):
            continue
        last = next((i for i, text in enumerate(lines[first:], first + 1)
                     if text.rstrip() == method[1] + "}"), first)
        if any(start <= last and end >= first or end < start and first <= start < last
               for start, end in spans):
            selected.add(UI + suite + "/" + method[2])
    return selected


def changed(base):
    root = Path(__file__).resolve().parents[1]
    result = set()
    compare = ["git", "diff", "--no-ext-diff", "--no-textconv", "--no-renames"]
    revisions = [oid(base), "HEAD", "--"]
    # A feature split should cost a hunk lookup only for changed sources.
    names = subprocess.check_output(
        [*compare, "--relative", "--name-only", "--diff-filter=AM", "-z", *revisions, UI],
        cwd=root, timeout=10)
    changed_paths = set(os.fsdecode(names).split("\0"))
    for path in (root / UI).rglob("*.swift"):
        if path.relative_to(root).as_posix() not in changed_paths:
            continue
        suite = suite_name(path.relative_to(root / UI))
        if not suite:
            continue
        diff = subprocess.check_output(
            [*compare, "-U0", *revisions, str(path)], cwd=root, text=True, timeout=10)
        result.update(affected(suite, path.read_text(), diff))
    return result


def indexes():
    if os.environ.get("MILES_GATE_HELD") != "1":
        return []
    if os.environ.get("MILES_BATCH") == "true":
        members = os.environ.get("MILES_UI_MEMBERS", "")
    elif os.environ.get("GITHUB_EVENT_NAME") == "pull_request":
        match = re.fullmatch(r"refs/pull/([0-9]+)/merge", os.environ.get("GITHUB_REF", ""))
        members = match[1] if match else ""
    else:
        return []
    if not re.fullmatch(r"[1-9]\d{0,9}(?:,[1-9]\d{0,9}){0,3}", members):
        return []
    return [ROOT / ("last-ui-" + n + ".json") for n in members.split(",")]


def previous(paths):
    cases = set()
    for path in paths:
        try:
            if (path.is_symlink() or not path.is_file() or path.stat().st_size > 16384
                    or time.time() - path.stat().st_mtime > 7 * 86400):
                continue
            saved = json.loads(path.read_text())
            if isinstance(saved, list):
                cases.update(c for c in saved if isinstance(c, str))
        except (OSError, ValueError):
            continue
    return cases


def remember(paths, logs):
    # Diagnostic names only, shared by the two CI listeners. Never replay a status.
    if not paths:
        return
    try:
        failed = set()
        for log in logs:
            with log.open(errors="replace") as stream:
                failed.update("/".join(m.groups()) for line in stream if (m := FAILED.match(line)))
        if not failed:
            return
        for path in paths:
            with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as temp:
                json.dump(sorted(failed), temp)
            os.replace(temp.name, path)
    except OSError:
        print("无法保存失败方法提示，保留本轮测试结果。")


def select(cases, paths, report):
    hints = previous(paths)
    base = os.environ.get("MILES_UI_BASE") or os.environ.get("PR_BASE_SHA")
    if base and paths:
        try:
            hints.update(changed(base))
        except (OSError, ValueError, subprocess.SubprocessError):
            report("无法确定界面测试差异，保留原有测试清单。")
    if PAPER_TEXT in cases & hints:
        # Preserve the normal shelf/keyboard setup before the first paper tap.
        # Only take a predecessor already required by this regression.
        hints.add(SHELF)
    if not (cases & hints) and os.environ.get("MILES_UI_PROBE") == "true":
        hints.add(UI + "WritingTests/testFingerDrawUndoAndReopen")
    return {c for c in cases & hints if c.startswith(UI)}

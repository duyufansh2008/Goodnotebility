"""Bounded, offline PR test selection on the exact tree under test.

stdout is a line protocol: either full, or one allowlisted XCTest suite per line.
Never interpret a filename from the diff as shell, a revision, or a test filter.
"""
import os
from pathlib import Path
import re
import subprocess
import sys

from pr_impact import SOURCES, WITNESSES

UNIT = "MilesWriteTests"
UI = "MilesWriteUITests"
# Conservative directory-level dependency closure, including cross-feature readers.
DOMAINS = {
    "Assistant": ("AssistantTests", "NativeServicesTests", "TutorContextTests",
                  "TutorPracticeTests", "TutorSourcesTests", "TutorStudioTests",
                  "SettingsNavigationTests"),
    "Ink": ("InkModelTests", "PencilTests", "BoardTests", "WebInkTests", "WritingTests"),
    "Documents": ("DocsTests", "InteropTests", "BoardTests", "TutorSourcesTests",
                  "SettingsNavigationTests"),
    "Settings": ("SettingsTests", "SettingsNavigationTests", "WritingTests"),
    "Sync": ("CloudTests", "DriveV2ReplayTests", "ICloudAutoBackupTests",
             "NativeServicesTests", "NotebookMirrorTests", "InteropTests"),
    "Search": ("SearchTests", "BoardTests", "NativeServicesTests"),
}
UI_SUITES = {"SettingsNavigationTests", "WritingTests", "HomeTests"}
KNOWN = {f"{UI if name in UI_SUITES else UNIT}/{name}"
         for group in DOMAINS.values() for name in group} | {f"{UI}/HomeTests"}
DOCS = {"CHANGELOG.md", "ios/CHANGELOG.md", "README.md", "ios/README.md",
        "docs/testing.md", "docs/ios-test-audit.md"}


def select(paths):
    sources, tests, domains = set(), set(), set()
    for p in paths:
        if p in DOCS:
            continue
        parts = p.split("/")
        if len(parts) == 4 and parts[:2] == ["ios", "MilesWrite"]:
            domain, name = parts[2:]
            stem, ext = os.path.splitext(name)
            if ext != ".swift" or stem not in SOURCES.get(domain, ()):
                return None
            domains.add(domain)
            if len(domains) > 1:
                return None  # Do not assume two edited modules are independent.
            sources.update(DOMAINS[domain])
            sources.update(suite for suite, _ in WITNESSES.get(domain + "/" + stem, ()))
        elif len(parts) == 3 and parts[0] == "ios" and parts[2].endswith(".swift"):
            name = parts[2][:-6]
            if parts[1] + "/" + name not in KNOWN:
                return None
            tests.add(name)
        else:
            return None
    if (sources and not tests <= sources) or (not sources and len(tests) > 1):
        return None  # Test edits outside the declared impact require offline full.
    suites = sources | tests
    if "SearchTests" in suites:
        # Never combine a whole-class inclusion with a nested exclusion of
        # live OCR. The full offline lane uses only the exclusion.
        return None
    return sorted(f"{UI if name in UI_SUITES else UNIT}/{name}" for name in suites) or None


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args], stderr=subprocess.DEVNULL)


def from_merge(root, expected_base, expected_head):
    # actions/checkout on pull_request materializes GitHub's synthetic merge.
    # Compare its first parent to that *actual tested tree*, not branch names,
    # the latest moving main, or GitHub's paginated changed-files API.
    if not all(re.fullmatch(r"[a-f0-9]{40}", value) for value in (expected_base, expected_head)):
        return None
    try:
        parents = git(root, "show", "-s", "--format=%P", "HEAD").decode().split()
        if parents != [expected_base, expected_head]:
            return None
        raw = git(root, "diff", "--name-status", "--no-renames", "-z", expected_base, "HEAD", "--")
        if not raw.endswith(b"\0"):
            return None
        fields = raw[:-1].split(b"\0")
        if len(fields) % 2 or any(status != b"M" for status in fields[::2]):
            return None  # Added/removed/renamed/type-changed file: unknown dependency edges.
        selected = select(os.fsdecode(p) for p in fields[1::2])
        if selected is not None and any(not (root / "ios" / (s + ".swift")).is_file() for s in selected):
            return None  # Moved/deleted test suite: let Xcode discover everything.
        return selected
    except (OSError, subprocess.CalledProcessError):
        return None


def verify(lines, groups, methods):
    # Same serial XCTest job/log as the aggregate xcresult summary. A single
    # stale selector must not turn green merely because a different suite ran.
    passed = set()
    pattern = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' passed \(\d+(?:\.\d+)? seconds?\)\.")
    for line in lines:
        match = pattern.fullmatch(line.rstrip("\r\n"))
        if match:
            passed.add("/".join(match.groups()))
    seen_groups = {value.rsplit("/", 1)[0] for value in passed}
    return sorted((set(groups) - seen_groups) | ({f"{UNIT}/{m}" for m in methods} - passed))


if __name__ == "__main__" and sys.argv[1:2] == ["--verify"]:
    with open(sys.argv[2], errors="replace") as log:
        missing = verify(log, Path(sys.argv[3]).read_text().splitlines(), sys.argv[4:])
    if missing:
        sys.exit("No passing XCTest evidence for: " + ", ".join(missing))
elif __name__ == "__main__":
    suites = from_merge(Path(__file__).resolve().parents[2],
                        os.environ.get("PR_BASE_SHA", ""), os.environ.get("PR_HEAD_SHA", ""))
    print("\n".join(suites or ["full"]))

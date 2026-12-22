"""Bounded, offline PR test selection on the exact tree under test.

stdout is a line protocol: either full, or one allowlisted XCTest suite per line.
Never interpret a filename from the diff as shell, a revision, or a test filter.
"""
import os
from pathlib import Path
import re
import subprocess
import sys

from native_membership import owns
from pr_impact import SOURCES, WITNESSES
from xctest_sources import is_extension, suite_name

UNIT = "MilesWriteTests"
UI = "MilesWriteUITests"
# Conservative directory-level dependency closure, including cross-feature readers.
DOMAINS = {
    "App": ("BoardTests", "SettingsTests", "HomeTests", "TutorRevealDraftTests"),
    "Canvas": ("BoardTests", "DocsTests", "PencilTests", "InteropTests", "DeskLifetimeTests",
               "SettingsTests", "HomeTests", "WritingTests", "SettingsNavigationTests",
               "InkModelTests", "WebInkTests", "AssistantTests", "AssistantSessionTests", "TutorRevealDraftTests"),
    "Assistant": ("AssistantTests", "AssistantSessionTests", "NativeServicesTests", "TutorContextTests",
                  "TutorPracticeTests", "TutorSourcesTests", "TutorStudioTests",
                  "SettingsNavigationTests", "TutorRevealDraftTests"),
    "Ink": ("InkModelTests", "PencilTests", "BoardTests", "WebInkTests", "WritingTests", "TutorRevealDraftTests"),
    "Documents": ("DocsTests", "DeskLifetimeTests", "InteropTests", "BoardTests", "TutorSourcesTests",
                  "SettingsNavigationTests"),
    "Journal": ("JournalTests", "SettingsTests", "SettingsNavigationTests", "NativeServicesTests"),
    "Settings": ("SettingsTests", "SettingsNavigationTests", "WritingTests"),
    "Sync": ("CloudTests", "CloudSessionTests", "DriveV2ReplayTests", "ICloudAutoBackupTests",
             "NativeServicesTests", "NotebookMirrorTests", "InteropTests"),
    "Search": ("SearchTests", "BoardTests", "NativeServicesTests"),
}
UI_SUITES = {"SettingsNavigationTests", "WritingTests", "HomeTests", "TutorRevealDraftTests"}
KNOWN = {f"{UI if name in UI_SUITES else UNIT}/{name}"
         for group in DOMAINS.values() for name in group} | {
             f"{UNIT}/StorageTransactionTests", f"{UNIT}/LocalizationTests",
         }
# The sparse pilot contains only ios/ci. Match the same data paths as pr_scope.
NATIVE_NOTE = re.compile(r"changes/(ios|development)/[a-f0-9]{32}\.md")
DOCS = {"CHANGELOG.md", "ios/CHANGELOG.md", "README.md", "ios/README.md",
        "docs/testing.md", "docs/ios-test-audit.md"}


def documentation(path):
    return path in DOCS or path.startswith("docs/") or bool(NATIVE_NOTE.fullmatch(path) or
        re.fullmatch(r"(?:ios/|ios/ci/)?[^/]+\.md", path))


def select(paths):
    sources, tests, domains = set(), set(), set()
    ui_files = 0
    for p in paths:
        if documentation(p):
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
        elif p == f"ios/{UI}/Support/UITestSupport.swift":
            tests.update(UI_SUITES)
        elif len(parts) in (3, 4) and parts[0] == "ios" and parts[1] in (UNIT, UI):
            name = suite_name("/".join(parts[2:]))
            if not name or f"{parts[1]}/{name}" not in KNOWN:
                return None
            tests.add(name)
            if parts[1] == UI:
                ui_files += 1
        else:
            return None
    if (sources and not tests <= sources) or (not sources and len(tests) > 1 and not tests <= UI_SUITES):
        return None  # Test edits outside the declared impact require offline full.
    suites = sources | tests
    # Keep the complete UI lane for Home, shared helpers and multi-file UI changes.
    if "HomeTests" in tests or ui_files > 1:
        suites.update(UI_SUITES)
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
        commit = git(root, "show", "-s", "--format=%H %P", "HEAD").decode().split()
        if len(commit) != 3 or commit[1:] != [expected_base, expected_head]:
            return None
        revision = commit[0]
        if not re.fullmatch(r"[a-f0-9]{40}", revision):
            return None
        raw = git(root, "diff", "--name-status", "--no-renames", "-z", expected_base, revision, "--")
        if not raw.endswith(b"\0"):
            return None
        fields = raw[:-1].split(b"\0")
        if len(fields) % 2:
            return None
        for status, raw_path in zip(fields[::2], fields[1::2]):
            path = os.fsdecode(raw_path)
            if documentation(path):
                continue
            parts = path.split("/")
            if len(parts) == 4 and parts[0] == "ios" and parts[1] in (UNIT, UI) and parts[2] != "Support":
                # Only admit new tests inside a known class. The name, declaration
                # and target must agree in the tested tree, even on a new file.
                if status not in (b"A", b"M") or f"{parts[1]}/{parts[2]}" not in KNOWN:
                    return None
                body = git(root, "show", f"{revision}:{path}").decode()
                if not is_extension(parts[2], body):
                    return None
            elif status != b"M":
                return None
        paths = [os.fsdecode(p) for p in fields[1::2]]
        selected = select(paths)
        if selected is None:
            return None
        if all(f"{UI}/{name}" in selected for name in UI_SUITES):
            # Shared helpers can affect a new UI suite even before routing knows
            # its name. A full lane discovers all suites in that case.
            roots = git(root, "ls-tree", "--name-only", "-z", f"{revision}:ios/{UI}")
            if {os.fsdecode(p[:-6]) for p in roots.split(b"\0") if p.endswith(b".swift")} != UI_SUITES:
                return None
        # Names eligible for the hand-reviewed routing must also be actual
        # members of their expected Xcode target at this tested merge revision.
        membership = {p: p.split("/")[1] for p in paths if not documentation(p)}
        membership.update({f"ios/{s}.swift": s.split("/")[0] for s in selected})
        return selected if owns(root, git, revision, membership) else None
    except (OSError, UnicodeError, subprocess.CalledProcessError):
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

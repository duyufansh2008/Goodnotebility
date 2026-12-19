"""Fixed offline diagnostics. Never turn workflow input into a raw XCTest filter."""
import json
from pathlib import Path
import re
import sys

from pr_tests import DOMAINS, UI, UI_SUITES, UNIT
from test_shards import partition

EDITOR = f"{UI}/SettingsNavigationTests/testFilesTutorialAndJournalReturnToBoard"
PAIR = [f"{UI}/HomeTests/testNativeDemoAndOpenLocalBoard",
        f"{UI}/WritingTests/testFingerDrawUndoAndReopen"]
UI_GROUPS = {"writing": "WritingTests", "settings": "SettingsNavigationTests", "home": "HomeTests"}
FEATURES = {"ink": "Ink", "assistant": "Assistant", "sync": "Sync", "documents": "Documents"}
SMOKE = Path(__file__).with_name("smoke-tests.txt")


def selection(suite):
    if suite == "smoke":
        filters = [f"{UNIT}/{method}" for method in SMOKE.read_text().splitlines()]
    elif suite == "editor":
        filters = [EDITOR]
    elif suite == "pair":
        filters = PAIR
    elif suite in UI_GROUPS:
        filters = [f"{UI}/{UI_GROUPS[suite]}"]
    elif suite in FEATURES:
        filters = [f"{UNIT}/{name}" for name in DOMAINS[FEATURES[suite]] if name not in UI_SUITES]
    else:
        raise ValueError("Unknown diagnostic suite")
    if not filters:
        raise ValueError("Empty diagnostic suite")
    return filters, expand(filters)


def expand(filters):
    available = {case for group in partition().values() for case in group["expected"]}
    if not filters:
        return available
    expected = set()
    for selector in filters:
        matches = {case for case in available if case == selector or case.startswith(selector + "/")}
        if not matches or matches & expected or selector == f"{UNIT}/SearchTests":
            raise ValueError("Invalid or overlapping offline filter")
        expected.update(matches)
    if not expected:
        raise ValueError("Empty diagnostic suite")
    return expected


def verify(out, expected, log="xcodebuild.log", allowed_skip=None):
    summary = json.loads((out / "summary.json").read_text())
    pattern = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' (passed|skipped) \((\d+(?:\.\d+)?) seconds?\)\.")
    with (out / log).open(errors="replace") as lines:
        rows = [m.groups() for line in lines if (m := pattern.fullmatch(line.rstrip("\r\n")))]
    passed = ["/".join(row[:3]) for row in rows if row[3] == "passed"]
    skips = ["/".join(row[:3]) for row in rows if row[3] == "skipped"]
    if (not expected or summary.get("result") != "Passed"
            or any(type(summary.get(k)) is not int for k in ("passedTests", "failedTests", "skippedTests"))
            or summary.get("failedTests") != 0
            or any(case != allowed_skip for case in skips) or summary.get("skippedTests") != len(skips)
            or summary.get("passedTests") != len(passed) or sorted(passed + skips) != sorted(expected)):
        raise ValueError("Diagnostic result does not match the requested offline cases")
    print(f"Verified {len(expected)} selected cases.")
    return {"/".join(row[:3]): float(row[4]) for row in rows if row[0] == UI and row[3] == "passed"}


if __name__ == "__main__":
    filters, expected = selection(sys.argv[1])
    if len(sys.argv) == 2:
        print("\n".join(filters))
    else:
        out = Path(sys.argv[2])
        verify(out, expected)
        if sys.argv[1] == "pair" and not (out / "second").exists():
            sys.exit("单机用例已通过，本次未验证双机并行。")

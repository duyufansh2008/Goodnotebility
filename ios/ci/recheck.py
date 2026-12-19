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
    available = {case for group in partition().values() for case in group["expected"]}
    expected = set()
    for selector in filters:
        matches = {case for case in available if case == selector or case.startswith(selector + "/")}
        if not matches or matches & expected or selector == f"{UNIT}/SearchTests":
            raise ValueError("Invalid or overlapping offline filter")
        expected.update(matches)
    if not expected:
        raise ValueError("Empty diagnostic suite")
    return filters, expected


def verify(out, expected, log="xcodebuild.log"):
    summary = json.loads((out / "summary.json").read_text())
    pattern = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' passed \(\d+(?:\.\d+)? seconds?\)\.")
    with (out / log).open(errors="replace") as lines:
        passed = ["/".join(m.groups()) for line in lines if (m := pattern.fullmatch(line.rstrip("\r\n")))]
    if (summary.get("result") != "Passed" or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0
            or summary.get("passedTests") != len(expected) or sorted(passed) != sorted(expected)):
        raise ValueError("Diagnostic result does not match the requested offline cases")
    print(f"Verified {len(expected)} focused cases.")


if __name__ == "__main__":
    filters, expected = selection(sys.argv[1])
    if len(sys.argv) == 2:
        print("\n".join(filters))
    else:
        out = Path(sys.argv[2])
        if (out / "second").exists():
            from recheck_pair import verify_pair
            verify_pair(out, expected)
        else:
            verify(out, expected)
            if sys.argv[1] == "pair":
                sys.exit("单机用例已通过，本次未验证双机并行。")

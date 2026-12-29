"""Fixed offline diagnostics. Never turn workflow input into a raw XCTest filter."""
import json
import math
import os
from pathlib import Path
import re
import sys

from pr_tests import DOMAINS, UI, UI_SUITES, UNIT
from test_shards import partition

EDITOR = f"{UI}/SettingsNavigationTests/testFilesTutorialAndJournalReturnToBoard"
TEXT_EDITOR = f"{UI}/SettingsNavigationTests/testCanvasTextCommitsAndUndoesFromPaper"
SHELF = [f"{UI}/HomeTests/testShelfRestoresTheSameNotebookFromRecentlyRemovedAfterRelaunch",
         f"{UI}/HomeTests/testUnratedReviewCardRestoresNativeTextAndInkAfterCloseAndColdLaunch",
         f"{UI}/SettingsNavigationTests/testWideShelfDistinguishesSameNameCategoriesAcrossColdLaunch"]
PAIR = [f"{UI}/HomeTests/testNativeDemoAndOpenLocalBoard",
        f"{UI}/WritingTests/testFingerDrawUndoAndReopen"]
PERFORMANCE = [PAIR[0], f"{UNIT}/BoardTests/testPDFAndSearchFixturesPreserveTheRequestedPageAndText"]
SCENARIOS = {"launch", "resume", "shelf", "switch", "raster", "pan", "frames", "search", "vision", "audioInk"}
UI_GROUPS = {"writing": "WritingTests", "settings": "SettingsNavigationTests", "home": "HomeTests",
             "tutor-ui": "TutorRevealDraftTests"}
UI_CASES = {
    "page-ui": [
        f"{UI}/WritingTests/testBothPageControlsOpenThumbnailsAndJumpWithoutAddingPages",
        f"{UI}/WritingTests/testLandscapeWritingToolsAndPageNavigationKeepTheSameNotebook",
        f"{UI}/SettingsNavigationTests/testLandscapeTextToolLeavesTheLowerLineVisibleAboveTheKeyboard",
    ],
    "ink-ui": [
        f"{UI}/HomeTests/testLandscapeAnswerRemainsWritableAcrossNarrowReopenAndClearUndo",
        f"{UI}/WritingTests/testLandscapeLassoResizesAtTheActionBarAndUndoRestoresTheInk",
    ],
    "export-ui": [
        f"{UI}/WritingTests/testWholeNotebookPDFProgressCancelsAndRetriesFromTheSameEditor",
        f"{UI}/WritingTests/testDismissingExcelShareAllowsWholePDFAndBackupInTheSameNotebook",
    ],
}
FEATURES = {"ink": "Ink", "assistant": "Assistant", "sync": "Sync", "documents": "Documents"}
SMOKE = Path(__file__).with_name("smoke-tests.txt")


def diagnostic(case):
    for suite, methods in UI_CASES.items():
        if case in methods:
            return suite
    return next((suite for suite, name in UI_GROUPS.items() if case.startswith(f"{UI}/{name}/")), None)


def selection(suite, part="0"):
    if suite == "smoke":
        filters = [f"{UNIT}/{method}" for method in SMOKE.read_text().splitlines()]
    elif suite == "editor":
        filters = [EDITOR, TEXT_EDITOR]
    elif suite == "shelf":
        filters = SHELF
    elif suite == "performance":
        filters = PERFORMANCE
    elif suite == "pair":
        if part not in ("0", "1", "2"):
            raise ValueError("Unknown diagnostic part")
        filters = PAIR if part == "0" else [PAIR[int(part) - 1]]
    elif suite in UI_CASES:
        filters = UI_CASES[suite]
    elif suite in UI_GROUPS:
        filters = [f"{UI}/{UI_GROUPS[suite]}"]
    elif suite in FEATURES:
        filters = [f"{UNIT}/{name}" for name in DOMAINS[FEATURES[suite]] if name not in UI_SUITES]
        # Sync installs a checkpoint and may replace the shelf index. Keep
        # this extra diagnostic coverage separate from PR impact selection.
        transactions = f"{UNIT}/StorageTransactionTests"
        if suite == "sync" and transactions not in filters:
            filters.append(transactions)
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


def verify(out, expected):
    summary = json.loads((out / "summary.json").read_text())
    pattern = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' passed \(\d+(?:\.\d+)? seconds?\)\.")
    with (out / "xcodebuild.log").open(errors="replace") as log:
        passed = ["/".join(m.groups()) for line in log if (m := pattern.fullmatch(line.rstrip("\r\n")))]
    if (summary.get("result") != "Passed" or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0
            or summary.get("passedTests") != len(expected) or sorted(passed) != sorted(expected)):
        raise ValueError("Diagnostic result does not match the requested offline cases")
    print(f"Verified {len(expected)} focused cases.")


def performance(out, sha):
    """Collect only synthetic numeric samples. Never copy arbitrary log lines."""
    rows = []
    with (out / "xcodebuild.log").open(errors="replace") as log:
        for line in log:
            if not line.startswith("native-benchmark-v1 "):
                continue
            name, values = line.removeprefix("native-benchmark-v1 ").strip().split(" ", 1)
            row = json.loads(values)
            if (name not in SCENARIOS or not isinstance(row, dict) or not row
                    or not row.keys() <= {"elapsedMS", "cpuMS", "footprintMB", "operations", "hits",
                                         "overruns", "intervalMS", "first", "available", "thermal", "lowPower",
                                         "mainMS", "processedBytes", "targetMS"}
                    or not all(type(n) in (float, int) and math.isfinite(n) and n >= 0
                               for v in row.values() for n in (v if isinstance(v, list) else [v]))):
                raise ValueError("Unexpected benchmark sample")
            if name == "frames":
                if (set(row) != {"intervalMS", "targetMS"} or not all(isinstance(v, list) for v in row.values())
                        or not 0 < len(row["intervalMS"]) == len(row["targetMS"]) <= 64):
                    raise ValueError("Invalid display interval sample")
            elif "elapsedMS" not in row or any(isinstance(v, list) for v in row.values()):
                raise ValueError("Missing benchmark duration")
            rows.append(dict(scenario=name, **row))
    if {r["scenario"] for r in rows} != SCENARIOS:
        raise ValueError("Missing benchmark scenarios")
    counts = [r.get("operations") for r in rows if r["scenario"] == "pan"]
    if counts != [sum(len(r["intervalMS"]) for r in rows if r["scenario"] == "frames")]:
        raise ValueError("Incomplete display interval samples")
    report = dict(version=1, commit=sha, target="iPad Simulator", configuration="Debug", samples=rows)
    (out / "performance.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(f"Recorded {len(rows)} benchmark rows without performance thresholds.")


if __name__ == "__main__":
    part = os.environ.get("RECHECK_PART", "0")
    filters, expected = selection(sys.argv[1], part)
    if len(sys.argv) == 2:
        print("\n".join(filters))
    else:
        verify(Path(sys.argv[2]), expected)
        if sys.argv[1] == "performance":
            performance(Path(sys.argv[2]), os.environ["RECHECK_SHA"])
        if sys.argv[1] == "pair":
            from recheck_pair import interval
            start, end = interval(Path(sys.argv[2]) / "lane-0.log")
            print(f"native-xctest {start.isoformat()} {end.isoformat()} seconds={(end-start).total_seconds():.3f}")
            label = {"1": "first", "2": "second"}[part]
            with open(os.environ["GITHUB_OUTPUT"], "a") as out:
                print(f"{label}={start.isoformat()},{end.isoformat()}", file=out)

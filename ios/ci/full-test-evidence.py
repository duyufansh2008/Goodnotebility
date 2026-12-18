"""Count *distinct* passed XCTest cases in the serial, unformatted xcodebuild log.

Supplement the xcresult aggregate after xcodebuild has succeeded. A retry is
not a second case, and a suite banner, skipped case or bare bundle name is not
execution proof. Do not include test names, user data or attachments in the report.
"""
import json
from pathlib import Path
import re
import subprocess
import sys


def main(directory):
    summary = json.loads((directory / "summary.json").read_text())
    targets = {target: set() for target in ("MilesWriteTests", "MilesWriteUITests")}
    case = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.([^]\s]+) ([^]\r\n]+)\]' passed \(\d+(?:\.\d+)? seconds?\)\.")
    with (directory / "xcodebuild.log").open(errors="replace") as log:
        for line in log:
            record = case.fullmatch(line.rstrip("\r\n"))
            if record:
                target, suite, method = record.groups()
                targets[target].add((suite, method))
    counts = {target: len(cases) for target, cases in targets.items()}
    evidence = {
        "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "xcresult": {key: summary.get(key) for key in ("result", "passedTests", "failedTests", "skippedTests")},
        "distinctPassedXCTestCasesObserved": counts,
    }
    (directory / "full-test-evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
    print("Full iPad XCTest evidence:", json.dumps(evidence, sort_keys=True))
    if not all(counts.values()):
        sys.exit("Full suite missing a passed XCTest case in one or more required targets.")


if __name__ == "__main__":
    main(Path(sys.argv[1]))

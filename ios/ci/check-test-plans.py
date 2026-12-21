#!/usr/bin/env python3
"""Check the native test-plan partition from source, without an SDK or simulator."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
from xml.etree import ElementTree as ET

from xctest_sources import first_splits, source_map, suite_files

IOS = Path(__file__).resolve().parents[1]
PROJECT = IOS / "MilesWrite.xcodeproj"
SCHEMES = PROJECT / "xcshareddata/xcschemes"
PLANS = ("Core", "Ink", "Storage", "Assistant", "UI", "Integration")
LIVE = "SearchTests/testLivePaddleModelsAndVerifiedCacheReuse()"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inventory(bundle):
    return set(source_map(IOS / bundle))


def expand(selectors, inventory):
    selected = set()
    for name in selectors:
        matches = {x for x in inventory if x == name or x.startswith(name + "/")}
        require(matches, f"Stale XCTest selector: {name}")
        require(not selected & matches, f"Overlapping XCTest selector: {name}")
        selected |= matches
    return selected


def partitions():
    primary = ET.parse(SCHEMES / "MilesWrite.xcscheme")
    refs = primary.findall("./TestAction/Testables/TestableReference/BuildableReference")
    targets = {r.get("BlueprintName"): r.get("BlueprintIdentifier") for r in refs}
    focused = ET.parse(SCHEMES / "MilesWriteFocused.xcscheme")
    refs = focused.findall("./TestAction/TestPlans/TestPlanReference")
    expected = {f"container:TestPlans/{p}Tests.xctestplan" for p in PLANS}
    require(len(refs) == len(expected) and {r.get("reference") for r in refs} == expected,
            "Focused scheme must reference all six plans exactly once")
    require(sum(r.get("default") == "YES" for r in refs) == 1, "Need exactly one default plan")

    unit, ui = inventory("MilesWriteTests"), inventory("MilesWriteUITests")
    require(LIVE in unit, "Opt-in OCR selector is stale")
    owners = Counter()
    expected_skips = {LIVE}
    parts = {}
    for name in PLANS:
        plan = json.loads((IOS / "TestPlans" / f"{name}Tests.xctestplan").read_text())
        require(plan["version"] == 1 and len(plan["configurations"]) == 1
                and len(plan["testTargets"]) == 1, f"Unexpected run configuration in {name}")
        entry = plan["testTargets"][0]
        bundle = "MilesWriteUITests" if name == "UI" else "MilesWriteTests"
        require(entry["target"] == {"containerPath": "container:MilesWrite.xcodeproj",
                                    "identifier": targets[bundle], "name": bundle},
                f"Wrong target in {name}")
        require(entry["parallelizable"] is (name == "Core") and entry.get("enabled", True),
                f"Wrong parallelism or disabled target in {name}")
        if name == "UI":
            require("selectedTests" not in entry and "skippedTests" not in entry,
                    "All UI cases must be retained")
            selected = ui
        elif name == "Integration":
            require("selectedTests" not in entry and set(entry["skippedTests"]) == expected_skips,
                    "Integration must take all remaining offline unit cases, including future ones")
            selected = unit - expand(entry["skippedTests"], unit)
        else:
            require("skippedTests" not in entry and entry.get("selectedTests"), f"Invalid filter in {name}")
            selectors = entry["selectedTests"]
            if name == "Core":
                require(all(re.fullmatch(r"\w+/test\w+\(\)", s) for s in selectors),
                        "Parallel Core requires explicit audited methods, never whole/new suites")
                for suite in {s.split("/")[0] for s in selectors}:
                    text = "\n".join(path.read_text() for path in suite_files(IOS / bundle, suite))
                    require(not re.search(r"\bfunc\s+(?:setUp|tearDown)(?:WithError)?\s*\(", text),
                            f"Recheck parallel safety: {suite} now has a shared fixture lifecycle")
            expected_skips.update(selectors)
            selected = expand(selectors, unit)
        require(selected, f"Empty focused plan: {name}")
        owners.update((bundle, test) for test in selected)
        def qualified(selector):
            return f"{bundle}/{selector.removesuffix('()')}"
        parts[name.lower()] = {
            # Preserve target-wide discovery for UI and the integration catch-all;
            # an unexpected runtime case then fails evidence rather than disappearing.
            "only": sorted(map(qualified, entry["selectedTests"])) if "selectedTests" in entry else [bundle],
            "skip": sorted(map(qualified, entry.get("skippedTests", []))),
            "expected": sorted(map(qualified, selected)),
        }

    expected_cases = {("MilesWriteTests", test) for test in unit - {LIVE}}
    expected_cases.update(("MilesWriteUITests", test) for test in ui)
    require(set(owners) == expected_cases and all(n == 1 for n in owners.values()),
            "Each offline XCTest must appear in exactly one plan, never the live OCR test")
    return parts


def check_migrations(base):
    # The PR's native plan runs in a depth-two checkout. Inspect blobs only.
    require(re.fullmatch(r"[0-9a-f]{40}", base), "Invalid test migration base")
    bundles = ("MilesWriteTests", "MilesWriteUITests")

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=IOS.parent, timeout=15).decode()

    raw = git("ls-tree", "--name-only", "-rz", base, "--", *(f"ios/{bundle}" for bundle in bundles))
    previous = {IOS.parent / path for path in raw.split("\0") if path.endswith(".swift")}
    for bundle in bundles:
        rows = first_splits(IOS / bundle, previous, lambda path: git("show", f"{base}:{path.relative_to(IOS.parent)}"))
        for suite, total, moved, assertions in rows:
            print(f"{bundle}/{suite}.swift -> {suite}/: moved {moved}/{total} methods, "
                  f"retained all selectors and {assertions} assertion lines")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sources", action="store_true", help="Print the current XCTest selector to source map")
    args = parser.parse_args()
    parts = partitions()
    if args.sources:
        paths = {f"{bundle}/{selector.removesuffix('()')}": str(path.relative_to(IOS.parent))
                 for bundle in ("MilesWriteTests", "MilesWriteUITests")
                 for selector, path in source_map(IOS / bundle).items()}
        print(json.dumps(paths, indent=2, sort_keys=True))
        return
    if os.getenv("GITHUB_EVENT_NAME") == "pull_request" and os.getenv("PR_BASE_SHA"):
        check_migrations(os.environ["PR_BASE_SHA"])
    amounts = {name: len(parts[name.lower()]["expected"]) for name in PLANS}
    print("Static focused plan selection: " + ", ".join(f"{k}={v}" for k, v in amounts.items()))
    print(f"{sum(amounts.values())} unique offline cases, 1 opt-in live OCR case excluded (not executed).")


if __name__ == "__main__":
    main()

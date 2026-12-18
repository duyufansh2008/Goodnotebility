#!/usr/bin/env python3
"""Check the native test-plan partition from source, without an SDK or simulator."""
from collections import Counter
import json
from pathlib import Path
import re
from xml.etree import ElementTree as ET

IOS = Path(__file__).resolve().parents[1]
PROJECT = IOS / "MilesWrite.xcodeproj"
SCHEMES = PROJECT / "xcshareddata/xcschemes"
PLANS = ("Core", "Ink", "Storage", "Assistant", "UI", "Integration")
LIVE = "SearchTests/testLivePaddleModelsAndVerifiedCacheReuse()"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def inventory(bundle):
    # Repository convention: one XCTestCase per source file, optionally with
    # extensions. Fail visibly if the source shape changes rather than guessing.
    methods = set()
    for source in sorted((IOS / bundle).rglob("*.swift")):
        body = source.read_text()
        cases = re.findall(r"(?m)^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b", body)
        tests = re.findall(r"(?m)^\s*(?:@\w+\s+)*func\s+(test\w+)\s*\(\s*\)", body)
        if not tests:
            continue
        require(cases == [source.stem], f"Inventory needs an explicit suite mapping: {source}")
        selectors = {f"{cases[0]}/{test}()" for test in tests}
        require(len(tests) == len(selectors) and not methods & selectors, f"Duplicate case: {source}")
        methods.update(selectors)
    require(methods, f"No tests found in {bundle}")
    return methods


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
                    text = (IOS / bundle / f"{suite}.swift").read_text()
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


def main():
    parts = partitions()
    amounts = {name: len(parts[name.lower()]["expected"]) for name in PLANS}
    print("Static focused plan selection: " + ", ".join(f"{k}={v}" for k, v in amounts.items()))
    print(f"{sum(amounts.values())} unique offline cases, 1 opt-in live OCR case excluded (not executed).")


if __name__ == "__main__":
    main()

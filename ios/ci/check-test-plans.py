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

from xctest_sources import METHOD, first_splits, source_map, suite_files, suite_name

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


def check_domains(root, parts):
    # The sparse split planner calls partitions() without the app tree.
    # Only the full-checkout CLI audits app directories. This check must not
    # admit a single additional file to the selective PR lane.
    from pr_tests import DOMAINS, SOURCES, UI, UI_SUITES, UNIT

    full_only = {"Storage": ("BoardTests", "StorageTransactionTests", "InteropTests")}
    require(not full_only.keys() & (SOURCES.keys() | DOMAINS.keys()), "Storage must retain full validation")
    mapped = DOMAINS | full_only
    actual = {source.parent.relative_to(root).as_posix() for source in root.rglob("*.swift")}
    require(actual == mapped.keys(), f"Unmapped Swift directories: {sorted(actual - mapped.keys())}, "
            f"stale mappings: {sorted(mapped.keys() - actual)}")
    available = {case.rsplit("/", 1)[0] for spec in parts.values() for case in spec["expected"]}
    for domain, suites in mapped.items():
        required = {f"{UI if suite in UI_SUITES else UNIT}/{suite}" for suite in suites}
        require(required and required <= available,
                f"{domain} needs mapped suites with offline tests: {sorted(required - available)}")


def review_counts(sources):
    # Lexical review signal only. Ignore moves between files of the same suite,
    # count no skipped-test guards, and never use counts to shrink the test plan.
    identifiers = set()
    assertions = 0
    for relative, text in sources:
        bundle, path = relative.split("/", 1)
        suite = suite_name(path)
        if suite:
            identifiers.update(f"{bundle}/{suite}/{name}" for name in METHOD.findall(text))
        assertions += sum(len(re.findall(r"\bXCT(?:Assert[A-Za-z]*|Fail|Unwrap)\s*\(", line))
                          for line in text.splitlines() if not line.lstrip().startswith("//"))
    return identifiers, assertions


def check_migrations(base):
    # The PR's native plan runs in a depth-two checkout. Inspect blobs only.
    require(re.fullmatch(r"[0-9a-f]{40}", base), "Invalid test migration base")
    bundles = ("MilesWriteTests", "MilesWriteUITests")

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=IOS.parent, timeout=15).decode()

    raw = git("ls-tree", "--name-only", "-rz", base, "--", *(f"ios/{bundle}" for bundle in bundles))
    previous = {IOS.parent / path for path in raw.split("\0") if path.endswith(".swift")}
    changed = git("diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--",
                  *(f"ios/{bundle}" for bundle in bundles))
    paths = [IOS.parent / path for path in changed.split("\0") if path.endswith(".swift")]
    if paths:
        before, old = review_counts((path.relative_to(IOS).as_posix(), git("show", f"{base}:{path.relative_to(IOS.parent)}"))
                                    for path in paths if path in previous)
        after, new = review_counts((path.relative_to(IOS).as_posix(), path.read_text())
                                   for path in paths if path.is_file())
        report = [f"改动的 XCTest 文件中，方法标识 {len(before)} → {len(after)}，"
                  f"断言调用文本 {old} → {new}（静态审阅提示，不能证明行为覆盖）。"]
        for label, items in (("移除", before - after), ("新增", after - before)):
            report.extend(f"- {label} `{item}`" for item in sorted(items))
        print("\n".join(report))
        if summary := os.getenv("GITHUB_STEP_SUMMARY"):
            with open(summary, "a") as stream:
                print("\n".join(report), file=stream)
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
    check_domains(IOS / "MilesWrite", parts)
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

"""Exact-SHA offline XCTest sharding. Does not boot, build, run or publish anything."""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import sys

import pr_tests

CI = Path(__file__).resolve().parent
ROOT = CI.parents[1]
# The same checked partition used by MilesWriteFocused; do not maintain a second map.
partition = runpy.run_path(str(CI / "check-test-plans.py"))["partitions"]
SELECTOR = re.compile(r"([A-Za-z_]\w*)/(test\w+)\(\)")
SHA = re.compile(r"[a-f0-9]{40}")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False)


def digest(value):
    return hashlib.sha256(canonical(value).encode()).hexdigest()


def unique(pairs):
    result = {}
    for k, value in pairs:
        require(k not in result, f"Duplicate JSON key: {k}")
        result[k] = value
    return result


def read_json(path):
    return json.loads(path.read_text(), object_pairs_hook=unique)


def make_plan(requested, commit, run, attempt, groups, parts):
    require(requested in ("changed", "full") and SHA.fullmatch(commit), "Invalid plan scope or checkout")
    smoke = {f"{pr_tests.UNIT}/{line}" for line in (CI / "smoke-tests.txt").read_text().splitlines()}
    available = {case for spec in parts.values() for case in spec["expected"]}
    require(smoke and smoke <= available, "Stale smoke case in offline plan")
    # Unknown diff/provenance or a now-empty suite cannot reduce the gate.
    narrowed = requested == "changed" and groups and all(
        g in pr_tests.KNOWN and any(c.rsplit("/", 1)[0] == g for c in available) for g in groups)
    mode = "changed" if narrowed else "full"
    shards = {}
    for name, part in parts.items():
        if narrowed:
            selected = sorted(c for c in part["expected"] if c in smoke or c.rsplit("/", 1)[0] in groups)
            if not selected:
                continue
            shards[name] = dict(only=selected, skip=[], expected=selected)
        else:
            shards[name] = part
    return dict(version=1, commit=commit, run=run, attempt=attempt, requestedMode=requested, mode=mode,
                matrix={"include": [{"id": name} for name in shards]}, shards=shards)


def checkout_plan(mode):
    sha = pr_tests.git(ROOT, "rev-parse", "HEAD").decode().strip()
    groups = None
    if mode == "changed":
        groups = pr_tests.from_merge(ROOT, os.getenv("PR_BASE_SHA", ""), os.getenv("PR_HEAD_SHA", ""))
    return make_plan(mode, sha, os.getenv("GITHUB_RUN_ID", ""), os.getenv("GITHUB_RUN_ATTEMPT", ""),
                     groups, partition())


def checked_plan(path):
    supplied = read_json(path)
    expected = checkout_plan(supplied["requestedMode"])
    require(canonical(expected) == canonical(supplied), "Plan differs from this checkout, scope or run attempt")
    return expected


def expected_receipt(plan, shard):
    expected = plan["shards"][shard]["expected"]
    return dict(version=1, commit=plan["commit"], planSHA256=digest(plan), shard=shard,
                distinctPasses=len(expected), passedCaseSetSHA256=digest(expected))


def structured_receipt(plan, shard, tree, summary):
    """Use the same xcresult for method evidence and summary, never console text."""
    require(isinstance(tree, dict), "missing xcresult records")
    roots = tree.get("testNodes")
    require(isinstance(roots, list) and len(roots) == 1, "expected one xcresult test plan")
    target = "MilesWriteUITests" if shard == "ui" else "MilesWriteTests"
    target_type = "UI test bundle" if shard == "ui" else "Unit test bundle"
    observed = Counter()

    def children(node, kind):
        require(isinstance(node, dict) and node.get("nodeType") == kind
                and node.get("result") == "Passed", f"unexpected or non-passing xcresult {kind}")
        nodes = node.get("children")
        require(isinstance(nodes, list) and nodes, f"missing xcresult {kind} children")
        return nodes

    def visit_suite(suite):
        for node in children(suite, "Test Suite"):
            require(isinstance(node, dict), "invalid xcresult suite member")
            if node.get("nodeType") == "Test Suite":
                visit_suite(node)
                continue
            require(node.get("nodeType") == "Test Case" and node.get("result") == "Passed",
                    "unexpected or non-passing xcresult case")
            identifier = node.get("nodeIdentifier")
            m = SELECTOR.fullmatch(identifier) if isinstance(identifier, str) else None
            require(m and m[1] == suite.get("name") and m[2] + "()" == node.get("name")
                    and node.get("nodeIdentifierURL") == f"test://com.apple.xcode/MilesWrite/{target}/{m[1]}/{m[2]}",
                    "wrong xcresult method identity")
            # A passed UI case may have an informational runtime warning. No
            # other child (including a retry or another result) is allowed.
            notices = node.get("children", [])
            require(isinstance(notices, list) and all(isinstance(n, dict)
                    and set(n) == {"nodeType", "name"} and n["nodeType"] == "Runtime Warning"
                    and isinstance(n["name"], str) and n["name"] for n in notices),
                    "unexpected xcresult case children (e.g. repeated attempt)")
            observed[f"{target}/{m[1]}/{m[2]}"] += 1

    bundles = children(roots[0], "Test Plan")
    require(len(bundles) == 1, "expected exactly one xcresult test bundle")
    suites = children(bundles[0], target_type)
    require(bundles[0].get("name") == target, "wrong xcresult test bundle")
    for suite in suites:
        visit_suite(suite)
    return attest(plan, shard, observed, summary)


def attest(plan, shard, observed, summary):
    expected = set(plan["shards"][shard]["expected"])
    require(summary.get("result") == "Passed" and type(summary.get("totalTestCount")) is int
            and summary["totalTestCount"] == len(expected)
            and type(summary.get("expectedFailures")) is int and summary["expectedFailures"] == 0
            and type(summary.get("passedTests")) is int and summary["passedTests"] == len(expected)
            and type(summary.get("failedTests")) is int and summary["failedTests"] == 0
            and type(summary.get("skippedTests")) is int and summary["skippedTests"] == 0,
            f"{shard}: xcresult missing, failed, skipped or incorrect total")
    missing = expected - observed.keys()
    extra = observed.keys() - expected
    repeated = {k for k, n in observed.items() if n != 1}
    require(not (missing or extra or repeated),
            f"{shard}: missing={sorted(missing)}, unexpected={sorted(extra)}, repeated={sorted(repeated)}")
    return expected_receipt(plan, shard)


def verify(plan, directory):
    names = {name + ".json" for name in plan["shards"]}
    require({p.name for p in directory.iterdir()} == names, "Missing or unexpected shard receipt file")
    total = 0
    for name in plan["shards"]:
        path = directory / (name + ".json")
        require(path.is_file() and not path.is_symlink(), "Expected a regular receipt")
        proof = expected_receipt(plan, name)
        require(canonical(read_json(path)) == canonical(proof), f"{name}: wrong checkout, attempt or coverage")
        total += proof["distinctPasses"]
    return dict(mode=plan["mode"], commit=plan["commit"], distinctPasses=total, shards=len(names))


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    sub = cli.add_subparsers(dest="command", required=True)
    sub.add_parser("plan").add_argument("--mode", required=True, choices=["full", "changed"])
    one = sub.add_parser("receipt")
    one.add_argument("--plan", type=Path, required=True)
    one.add_argument("--shard", required=True)
    one.add_argument("--tests", type=Path, required=True)
    one.add_argument("--summary", type=Path, required=True)
    all_shards = sub.add_parser("verify")
    all_shards.add_argument("--plan", type=Path, required=True)
    all_shards.add_argument("--receipts", type=Path, required=True)
    args = cli.parse_args()
    if args.command == "plan":
        result = checkout_plan(args.mode)
    else:
        plan = checked_plan(args.plan)
        if args.command == "receipt":
            result = structured_receipt(plan, args.shard, read_json(args.tests), read_json(args.summary))
        else:
            result = verify(plan, args.receipts)
    print(canonical(result))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError) as exc:
        sys.exit(str(exc))

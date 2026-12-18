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
CASE = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' passed \(\d+(?:\.\d+)? seconds?\)\.")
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


def receipt(plan, shard, lines, summary):
    observed = Counter()
    for line in lines:
        match = CASE.fullmatch(line.rstrip("\r\n"))
        if match:
            observed["/".join(match.groups())] += 1
    return attest(plan, shard, observed, summary)


def core_receipt(plan, shard, tree, summary):
    # Check bundle ownership independently of the leaf selector. Reject retries,
    # empty groups, and new/unknown shapes instead of claiming coverage.
    require(shard == "core" and plan["mode"] == "full", "unexpected parallel evidence scope")
    observed = Counter()

    def visit(nodes, parent):
        require(isinstance(nodes, list) and nodes, "missing Core result records")
        for node in nodes:
            kind, name = node["nodeType"], node["name"]
            children = node.get("children", [])
            require(node.get("result") == "Passed", "non-passing Core result node")
            if kind == "Test Plan" and parent is None:
                visit(children, kind)
            elif kind == "Unit test bundle" and name == "MilesWriteTests" and parent == "Test Plan":
                visit(children, kind)
            elif kind == "Test Suite" and parent in ("Unit test bundle", "Test Suite"):
                visit(children, kind)
            elif kind == "Test Case" and parent == "Test Suite" and children == []:
                selector = node["nodeIdentifier"]
                require(re.fullmatch(r"[A-Za-z_]\w*/test\w+\(\)", selector), "bad Core test identifier")
                observed["MilesWriteTests/" + selector[:-2]] += 1
            else:
                raise ValueError(f"unexpected Core result node: {kind}")

    visit(tree["testNodes"], None)
    return attest(plan, shard, observed, summary)


def attest(plan, shard, observed, summary):
    expected = set(plan["shards"][shard]["expected"])
    require(summary.get("result") == "Passed" and type(summary.get("passedTests")) is int
            and summary["passedTests"] == len(expected)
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
    evidence = one.add_mutually_exclusive_group(required=True)
    evidence.add_argument("--log", type=Path)
    evidence.add_argument("--core-tree", type=Path)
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
            summary = read_json(args.summary)
            if args.core_tree:
                result = core_receipt(plan, args.shard, read_json(args.core_tree), summary)
            else:
                with args.log.open(errors="replace") as log:
                    result = receipt(plan, args.shard, log, summary)
        else:
            result = verify(plan, args.receipts)
    print(canonical(result))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError) as exc:
        sys.exit(str(exc))

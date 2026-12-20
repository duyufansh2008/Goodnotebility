"""Build detached, read-only test candidates. Never push a ref or merge a PR."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from batch_queue import REPO, pending, summary
from merge_batch import compose, hydrate_batch_blobs, need, oid


def isolate(numbers, attempt):
    """Return only a group actually verified together. Never union two green halves."""
    tested = {}

    def run(group):
        key = tuple(group)
        if key not in tested:
            tested[key] = attempt(group)
        return tested[key]

    def visit(group):
        if run(group):
            return group
        if len(group) == 1:
            return []
        middle = len(group) // 2
        survivors = visit(group[:middle]) + visit(group[middle:])
        if survivors == group:
            # Both halves passed independently. The combination still failed.
            return []
        return survivors if survivors and run(survivors) else []

    passed = visit(numbers)
    return {"passed": passed, "tree": run(passed) if passed else None}


def prepare(base, selected):
    current = pending(base)
    need(all(current.get(m["pr"]) == m for m in selected), "batch changed before checkout")
    fetch_members(selected)
    hydrated = hydrate_batch_blobs(REPO, base, [m["head"] for m in selected], ".")
    if hydrated:
        summary(f"已按当前批次修复 {hydrated} 个缺少的 Git 文件对象。")


def fetch_members(selected):
    need(1 <= len(selected) <= 4, "invalid group")
    subprocess.run(["git", "fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
                    "origin", *[f"refs/pull/{m['pr']}/head" for m in selected]], check=True, timeout=120)
    for m in selected:
        subprocess.run(["git", "cat-file", "-e", oid(m["head"]) + "^{commit}"], check=True)


def candidate(base, selected, numbers, checkout="."):
    by_number = {m["pr"]: m for m in selected}

    def snapshot(repo, group):
        need(repo == REPO and group == numbers, "wrong group")
        return base, [dict(pr=n, head=by_number[n]["head"], individual_tree=by_number[n]["tree"],
                           individual_candidate=by_number[n]["merge"]) for n in group]

    return compose(REPO, numbers, checkout, snapshot, materialize=True, automatic=True)


def checkout(sha):
    subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "checkout", "--detach", oid(sha)], check=True)
    need(subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == sha, "checkout moved")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--"], check=True)


def run(base, selected, *, backlog=None):
    evidence = Path(os.environ["RUNNER_TEMP"]) / "batch-evidence"
    evidence.mkdir()
    summary(f"主线 {base}，本批提交 " + "、".join(f"#{m['pr']} {m['head']}" for m in selected))

    def attempt(group):
        if backlog:
            plan = backlog()
            need(plan["base"] == base and [m["pr"] for m in plan["ordered_members"]] == group, "changed group")
        else:
            plan = candidate(base, selected, group)
        sha, tree = plan["combined_commit"], plan["combined_tree"]
        checkout(sha)
        summary(f"验证 {group}，临时提交 {sha}，源码树 {tree}。")
        subprocess.run(["python3", "-B", "ios/ci/check-test-plans.py"], check=True)
        if backlog:
            sources = [p for m in selected for p in m["paths"] if p.endswith(".swift")]
            subprocess.run(["xcrun", "swiftc", "-frontend", "-parse", *sources], timeout=120, check=True)
        outputs = evidence.parent / "batch-step-output"
        outputs.write_text("")
        test = subprocess.run(["ios/ci/test.sh", "full"], env=dict(os.environ, GITHUB_OUTPUT=str(outputs)))
        directories = re.findall(r"^dir=(ios/build/Tests\.[a-zA-Z0-9]+)$", outputs.read_text(), re.M)
        need(len(directories) == 1, "missing test output")
        out = Path(directories[0])
        if test.returncode:
            log = (out / "xcodebuild.log").read_text(errors="replace")
            if backlog:
                raise RuntimeError("积压批次失败，保留证据，不重复启动模拟器")
            if re.search(r"Test Case .+ failed \(|\.swift:\d+:\d+: error:", log):
                summary(f"{group} 出现用例或编译错误。仅对失败组合分组定位。")
                return None
            raise RuntimeError("测试未完成或触发资源保护，停止拆分")
        result = json.loads((out / "full-test-evidence.json").read_text())
        need(result["commit"] == sha and result["xcresult"]["result"] == "Passed"
             and result["xcresult"]["failedTests"] == 0, "wrong XCTest evidence")
        subprocess.run(["bash", "tools/ci/device-checks.sh"], check=True)
        subprocess.run(["ios/ci/package.sh", "verify"], check=True)
        need(subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == sha, "moved checkout")
        subprocess.run(["git", "diff", "--quiet", "HEAD", "--"], check=True)
        record = {"plan": plan, "tests": result, "device_verified": True}
        (evidence / (sha + ".json")).write_text(json.dumps(record, indent=2))
        summary(f"{group} 完整离线用例和未签名设备验证通过。")
        if not backlog and group == numbers:
            try:
                subprocess.run(["python3", "-B", "ios/ci/offline_gate.py", "record-batch", str(out)],
                               input=json.dumps(plan), text=True, timeout=45, check=True)
            except (OSError, subprocess.SubprocessError):
                summary("未生成精确批次回执，主线须重新执行全量；已完成的本批验收不受影响。")
        return tree

    numbers = [m["pr"] for m in selected]
    result = {"passed": numbers, "tree": attempt(numbers)} if backlog else isolate(numbers, attempt)
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("result=" + json.dumps(result, separators=(",", ":")), file=out)


if __name__ == "__main__":
    env = os.environ
    need(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_REF"] == "refs/heads/main"
         and env["MILES_BATCH"] == "true", "main batch only")
    {"prepare": prepare, "run": run}[sys.argv[1]](oid(env["GITHUB_SHA"]), json.loads(env["BATCH"]))

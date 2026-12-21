"""Build detached, read-only test candidates. Never push a ref or merge a PR."""
from contextlib import chdir
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from batch_queue import BaselineChanged, REPO, matches, snapshot, summary
from merge_batch import MergeConflict, compose, hydrate_batch_blobs, need, oid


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


def prepare(base, selected, parent=None):
    current = snapshot(base)
    parent = parent or {}
    if not all(m["pr"] in current and matches(current[m["pr"]], base, m,
               published=parent.get("url") if m["pr"] in parent.get("order", []) else None)
               for m in selected):
        raise BaselineChanged("成员、审批或合并快照变化")
    fetch_members(selected)
    hydrated = hydrate_batch_blobs(REPO, base, [m["head"] for m in selected], ".")
    if hydrated:
        summary(f"已按当前批次修复 {hydrated} 个缺少的 Git 文件对象。")
    for m in selected:
        if m["tree"] is None:
            need(m["merge"] is None, "missing preview tree")
            # Only main and pinned heads are used. No PR checkout, hooks, merge
            # driver configuration, network or token in the merge-tree process.
            local = {"PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1",
                     "GIT_CONFIG_GLOBAL": os.devnull, "GIT_ATTR_NOSYSTEM": "1",
                     "GIT_NO_REPLACE_OBJECTS": "1", "GIT_NO_LAZY_FETCH": "1"}
            try:
                tree = subprocess.check_output(["git", "-c", "core.hooksPath=/dev/null", "merge-tree",
                        "--write-tree", "--no-messages", oid(base), oid(m["head"])], env=local, timeout=60)
            except subprocess.CalledProcessError as exc:
                if exc.returncode != 1:
                    raise
                raise MergeConflict(m["pr"], exc) from exc
            m["tree"] = oid(tree.decode().strip())
            summary(f"#{m['pr']} 服务端预览待更新，已按当前主线重建独立树 {m['tree']}。")


def fetch_members(selected):
    need(1 <= len(selected) <= 4, "invalid group")
    subprocess.run(["git", "fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
                    "origin", *[f"refs/pull/{m['pr']}/head" for m in selected]], check=True, timeout=120)
    for m in selected:
        subprocess.run(["git", "cat-file", "-e", oid(m["head"]) + "^{commit}"], check=True)


def candidate(base, selected, numbers, checkout=".", *, materialize=True):
    by_number = {m["pr"]: m for m in selected}

    def snapshot(repo, group):
        need(repo == REPO and group == numbers, "wrong group")
        return base, [dict(pr=n, head=by_number[n]["head"], individual_tree=by_number[n]["tree"],
                           individual_candidate=by_number[n]["merge"]) for n in group]

    return compose(REPO, numbers, checkout, snapshot, materialize=materialize, automatic=True)


def checkout(sha):
    subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "checkout", "--detach", oid(sha)], check=True)
    need(subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == sha, "checkout moved")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--"], check=True)


def device_attestation_observation(phase, sha, tree):
    """Read only the evidence that explains the device verifier's early guard."""
    def git(*args):
        try:
            return subprocess.check_output(
                ["git", *args], env=dict(os.environ, GIT_OPTIONAL_LOCKS="0"),
                stderr=subprocess.DEVNULL, timeout=3)
        except (OSError, subprocess.SubprocessError):
            return None

    def match(expected, actual):
        if actual is None or not re.fullmatch(rb"[a-f0-9]{40}", actual.strip()):
            return None
        return actual.strip() == expected.encode("ascii")

    head = git("rev-parse", "--verify", "HEAD")
    snapshot = git("rev-parse", "--verify", "HEAD^{tree}")
    status = git("status", "--porcelain", "--untracked-files=normal")
    tracked = untracked = None
    if status is not None:
        # Porcelain quotes embedded newlines. Count records, not file names;
        # an untracked directory may be summarized as one record.
        tracked = untracked = 0
        for line in status.split(b"\n"):
            if line.startswith(b"?? "):
                untracked = min(untracked + 1, 100)
            elif line:
                tracked = min(tracked + 1, 100)
    cache = os.environ.get("MILES_DEVICE_CACHE")
    tool_cache = os.environ.get("RUNNER_TOOL_CACHE")
    cache_scope = "disabled"
    if cache and not tool_cache:
        cache_scope = "tool_cache_missing"
    elif cache:
        # Mirror package.sh's lexical check, not a filesystem realpath check.
        prefix = f"{tool_cache}/Goodnotebility/v1/"
        suffix = "/Xcode-27C47/device"
        cache_scope = ("matches" if len(cache) >= len(prefix) + len(suffix)
                       and cache.startswith(prefix) and cache.endswith(suffix) else "outside_scope")
    report = {
        "phase": phase, "head_matches": match(sha, head), "tree_matches": match(tree, snapshot),
        "git_status_readable": status is not None, "tracked_entries_capped_at_100": tracked,
        "untracked_entries_capped_at_100": untracked, "cache_scope": cache_scope,
    }
    # Unlike the authoritative package.sh/source-revision.sh guard, this is
    # observation only. A diagnostic output failure must not replace its result.
    try:
        print("Batch device attestation: " + json.dumps(report, sort_keys=True), flush=True)
    except OSError:
        pass


def check_candidate(sha, tree, *, simulator=False):
    identity = subprocess.check_output(["git", "rev-parse", "HEAD", "HEAD^{tree}"], text=True).splitlines()
    need(identity == [oid(sha), oid(tree)], "batch commit or tree changed")
    status = subprocess.check_output(["git", "status", "--porcelain", "-z", "--untracked-files=all"])
    # These Xcode outputs stay in the simulator checkout for offline_gate.py.
    # Never exempt tracked changes or copy these directories to the device build.
    generated = (b"?? ios/MilesWrite.xcodeproj/project.xcworkspace/",
                 b"?? ios/NoteOCR/.swiftpm/xcode/")
    for entry in status.split(b"\0"):
        if entry:
            need(simulator and entry.startswith(generated), "unexpected batch checkout changes")


def verify_device(sha, tree):
    """Build the tested candidate from Git, without simulator-generated inputs."""
    device_attestation_observation("post_xctest", sha, tree)
    check_candidate(sha, tree, simulator=True)
    with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"], prefix="batch-device-") as temp:
        target = Path(temp) / "source"
        git = ["git", "-c", "core.hooksPath=/dev/null", "worktree"]
        subprocess.run([*git, "add", "--quiet", "--detach", str(target), sha], check=True)
        try:
            with chdir(target):
                device_attestation_observation("pre_device", sha, tree)
                try:
                    check_candidate(sha, tree)
                    subprocess.run(["ios/ci/package.sh", "verify"], check=True)
                    check_candidate(sha, tree)
                except (OSError, subprocess.SubprocessError, ValueError):
                    device_attestation_observation("device_failed", sha, tree)
                    raise
        finally:
            subprocess.run([*git, "remove", "--force", str(target)], check=True)
    check_candidate(sha, tree, simulator=True)


def run(base, selected, *, backlog=None):
    evidence = Path(os.environ["RUNNER_TEMP"]) / "batch-evidence"
    evidence.mkdir()
    summary(f"主线 {base}，本批提交 " + "、".join(f"#{m['pr']} {m['head']}" for m in selected))

    order = json.loads(os.environ["ORDER"]) if not backlog and os.environ.get("ORDER") else None
    tested = {}

    def attempt(group):
        if backlog:
            plan = backlog()
            need(plan["base"] == base and [m["pr"] for m in plan["ordered_members"]] == group, "changed group")
        else:
            plan = candidate(base, selected, group)
            if order and group == numbers:
                need(order["base"] == base and order["members"] == selected and order["order"] == numbers
                     and plan["plan_sha256"] == order["digest"] and plan["prefix_trees"] == order["trees"],
                     "different preflight candidate")
            tested[tuple(group)] = plan
        sha, tree = plan["combined_commit"], plan["combined_tree"]
        checkout(sha)
        summary(f"验证 {group}，临时提交 {sha}，源码树 {tree}。")
        subprocess.run(["python3", "-B", "tools/ci/changelog.py", "check"], check=True)
        subprocess.run(["python3", "-B", "ios/ci/check-test-plans.py"], check=True)
        # A move and a new lookup can pass alone but disagree in the combined tree.
        subprocess.run(["python3", "-B", "ios/ci/catalogs.py"], check=True, env=dict(os.environ, PR_BASE_SHA=base))
        if backlog:
            sources = [p for m in selected for p in m["paths"] if p.endswith(".swift")]
            subprocess.run(["xcrun", "swiftc", "-frontend", "-parse", *sources], timeout=120, check=True)
        outputs = evidence.parent / "batch-step-output"
        outputs.write_text("")
        device_attestation_observation("pre_xctest", sha, tree)
        check_candidate(sha, tree, simulator=True)
        test = subprocess.run(["ios/ci/test.sh", "full"], env=dict(
            os.environ, GITHUB_OUTPUT=str(outputs), MILES_UI_BASE=base,
            MILES_UI_MEMBERS=",".join(map(str, group))))
        directories = re.findall(r"^dir=(ios/build/Tests\.[a-zA-Z0-9]+)$", outputs.read_text(), re.M)
        need(len(directories) == 1, "missing test output")
        out = Path(directories[0])
        if test.returncode:
            if not backlog:
                failure = evidence.parent / "batch-failures" / sha
                failure.parent.mkdir(exist_ok=True)
                shutil.copytree(out, failure, symlinks=True)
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
        verify_device(sha, tree)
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
    if order and order.get("parent"):
        # A rejected lookahead is discarded. Never bisect the verified front.
        tree = attempt(numbers)
        result = {"passed": numbers if tree else [], "tree": tree}
    else:
        result = {"passed": numbers, "tree": attempt(numbers)} if backlog else isolate(numbers, attempt)
    if order:
        verified = tested[tuple(result["passed"])] if result["passed"] else None
        result.update(id=order["id"], trees=verified["prefix_trees"] if verified else [])
        (evidence.parent / "ios-verdict-v1.json").write_text(json.dumps(result))
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("result=" + json.dumps(result, separators=(",", ":")), file=out)


if __name__ == "__main__":
    env = os.environ
    need(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_REF"] == "refs/heads/main"
         and env["MILES_BATCH"] == "true", "main batch only")
    if sys.argv[1:] == ["reviewed-device"]:
        need(env["GITHUB_EVENT_NAME"] == "workflow_dispatch", "manual batch only")
        plan = json.loads((Path(env["RUNNER_TEMP"]) / "reviewed-batch.json").read_text())
        need(plan["base"] == env["GITHUB_SHA"], "reviewed batch base changed")
        verify_device(plan["combined_commit"], plan["combined_tree"])
    else:
        try:
            base, selected = oid(env["GITHUB_SHA"]), json.loads(env["BATCH"])
            need(sys.argv[1] in {"prepare", "run"}, "unexpected mode")
            if sys.argv[1] == "run":
                run(base, selected)
            else:
                prepare(base, selected, json.loads(env["ORDER"]).get("parent"))
                with open(env["GITHUB_OUTPUT"], "a") as out:
                    print("current=true", file=out)
        except BaselineChanged as error:
            summary(f"调度快照过期，跳过原生执行并重新规划。{error}")

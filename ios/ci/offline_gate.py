"""Exact offline test inventory and small, data-only PR receipts for main."""
import io
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
import zipfile

from sim_products import LOCK, fingerprint, pins, require
from test_shards import digest, partition, read_json

REPO = "duyufansh2008/Goodnotebility"
REPO_ID = 1491332487
OWNER = REPO.split("/")[0]
WIDGET = "MilesWriteTests/SettingsTests/testRecentWidgetReusesOnlyUnchangedProtectedPublication"
LIVE = "MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"
BATCH_WORKFLOW = "ios-auto-batch.yml"
BATCH_RUNS = f"actions/workflows/{BATCH_WORKFLOW}/runs?branch=main&per_page=100"
BATCH_ARTIFACT = "offline-auto-batch"
BATCH_TEST_STEP = "验证临时组合，按需定位失败"
BATCH_UPLOAD_STEP = "Upload exact full auto-batch receipt"
BATCH_FILE = "offline-batch-receipt.json"
NOTES = {b"CHANGELOG.md", b"ios/CHANGELOG.md"}
PRODUCT = re.compile(rb"ios/MilesWrite/([A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.(swift|xcstrings)")
TEST_SOURCE = re.compile(rb"ios/MilesWrite(?:UI)?Tests/([A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.swift")
CASE = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' (passed|skipped) \([0-9.]+ seconds?\)\.")


def inventory():
    return {case for group in partition().values() for case in group["expected"]}


def sample():
    return {"MilesWriteTests/" + s for s in Path(__file__).with_name("smoke-tests.txt").read_text().splitlines()} | {WIDGET}


def validate(summary, lines, expected):
    records = [m.groups() for line in lines if (m := CASE.fullmatch(line.rstrip("\r\n")))]
    passed = ["/".join(r[:3]) for r in records if r[3] == "passed"]
    skipped = ["/".join(r[:3]) for r in records if r[3] == "skipped"]
    require(expected and sorted(passed + skipped) == sorted(expected), "missing, extra or repeated offline test")
    require(set(skipped) <= {WIDGET}, "unexpected skipped test")
    require(summary["result"] == "Passed" and all(type(summary.get(k)) is int and summary[k] == n
            for k, n in [("passedTests", len(passed)), ("failedTests", 0), ("skippedTests", len(skipped)),
                         ("totalTestCount", len(expected)), ("expectedFailures", 0)]), "xcresult count mismatch")
    return sorted(skipped)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def inputs(sha=None):
    stamp = fingerprint(sha if sha is not None else os.environ["GITHUB_SHA"])
    del stamp["sha"]  # Bind commit identity separately. Simulator Debug embeds no device revision.
    stamp.update(tree=git("rev-parse", "HEAD^{tree}"), packages=pins(LOCK),
                 host=subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
                 runtime="24C64", device="iPad Pro 13-inch (M4)", inventory=digest(sorted(inventory())))
    return stamp


def oid(value):
    require(isinstance(value, str) and re.fullmatch("[a-f0-9]{40}", value), "bad git id")
    return value


def number(value):
    require(type(value) is int and value > 0, "bad id")
    return value


def api(path, binary=False):
    data = subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"], timeout=12, stderr=subprocess.DEVNULL)
    return data if binary else json.loads(data)


def read_receipt(raw, filename="offline-receipt.json"):
    require(len(raw) < 65536, "oversize evidence")
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        entry, = archive.infolist()
        mode = stat.S_IFMT(entry.external_attr >> 16)
        require(entry.filename == filename and 0 < entry.file_size < 16384 and not entry.is_dir()
                and mode in (0, stat.S_IFREG) and not (entry.flag_bits & 1), "unexpected evidence")
        return json.loads(archive.read(entry))


def local_repository(repo):
    return isinstance(repo, dict) and repo.get("id") == REPO_ID and repo.get("full_name") == REPO


def trusted_source(run):
    return (all(local_repository(run.get(k)) for k in ("repository", "head_repository"))
            and all((run.get(k) or {}).get("login") == OWNER for k in ("actor", "triggering_actor")))


def miss_reason(error):
    # Only controlled strings may reach the public log, never exception text.
    if isinstance(error, (TimeoutError, subprocess.TimeoutExpired)):
        return "查询超时"
    if isinstance(error, subprocess.CalledProcessError):
        return "查询命令失败"
    if isinstance(error, BatchAttemptChanged):
        return "批次尝试已变化或不可读"
    return {
        "moved base": "主线基线变化",
        "not one main merge": "主线包含多次合入",
        "not a merged local PR": "无法确认同仓合入",
        "untrusted run": "独立运行来源或状态不符",
        "no complete simulator gate": "无完整模拟器验证",
        "missing or expired evidence": "独立回执缺失或过期",
        "missing or expired batch proof": "批次回执缺失或过期",
        "receipt base changed": "独立基线变化",
        "receipt tree changed": "独立整库树变化",
        "PR attempt changed": "独立验证尝试变化",
        "batch receipt did not test this final tree": "批次最终树或回执身份不匹配",
        "batch member not merged as tested": "批次成员或顺序变化",
        "cancelled notification may have started": "取消通知可能已执行",
        "batch runs changed during wake checks": "核对通知时批次状态变化",
        "notification lookup budget exhausted": "通知核对超时",
        "too many cancelled batch notifications": "取消通知超过上限",
        "no eligible exact auto-batch receipt": "无匹配的批次回执",
    }.get(str(error), "证据缺失、格式异常或无法确认")


def candidate(sha, before, tree, get=api):
    # Use the latest PR attempt, never an earlier green run after a failure.
    pr, = get(f"commits/{oid(sha)}/pulls")
    require(pr["merged_at"] and pr["merge_commit_sha"] == sha and pr["base"]["ref"] == "main"
            and all(local_repository(pr[k]["repo"]) for k in ("base", "head")), "not a merged local PR")
    head = oid(pr["head"]["sha"])

    def latest_success():
        runs = get(f"actions/workflows/ios.yml/runs?event=pull_request&head_sha={head}&per_page=1")
        run, = runs["workflow_runs"]
        require(run["event"] == "pull_request" and run["path"] == ".github/workflows/ios.yml"
                and run["status"] == "completed" and run["conclusion"] == "success"
                and run["head_sha"] == head and trusted_source(run), "untrusted run")
        return number(run["id"]), number(run["run_attempt"])

    rid, attempt = latest_success()
    jobs = get(f"actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    job, = [j for j in jobs if j["name"] == "simulator"]
    require(job["run_id"] == rid and job.get("run_attempt", attempt) == attempt and job["head_sha"] == head
            and job["status"] == "completed" and job["conclusion"] == "success"
            and {"Test on iPad simulator", "Upload full PR receipt"} <=
            {s["name"] for s in job["steps"] if s["conclusion"] == "success"}, "no complete simulator gate")
    name = f"offline-pr-{attempt}"
    items = get(f"actions/runs/{rid}/artifacts?name={name}")["artifacts"]
    require(len(items) == 1, "missing or expired evidence")
    item, = items
    require(item["name"] == name and item["expired"] is False and 0 < item["size_in_bytes"] < 65536,
            "missing or expired evidence")
    receipt = read_receipt(get(f"actions/artifacts/{number(item['id'])}/zip", True))
    require(receipt["version"] == 1 and receipt["run"] == rid and receipt["attempt"] == attempt
            and receipt["pr"] == number(pr["number"]) and receipt["head"] == head
            and receipt["skipped"] in ([], [WIDGET]), "mismatched receipt")
    require(receipt["base"] == oid(before), "receipt base changed")
    require(receipt["inputs"]["tree"] == oid(tree), "receipt tree changed")
    merge = get("git/commits/" + oid(receipt["merge"]))
    require(merge["sha"] == receipt["merge"] and merge["tree"]["sha"] == tree
            and [p["sha"] for p in merge["parents"]] == [before, head], "different merge parents/tree")
    # A rerun or a newer run on the same head can supersede the attempt while
    # we read its jobs, artifact and merge. Recheck the head, not just the ID.
    require(latest_success() == (rid, attempt), "PR attempt changed")
    return receipt


class ReceiptIneligible(ValueError):
    """Policy exclusions are expected, even when the batch itself passed."""


def product_delta(base, tested):
    from pr_tests import NATIVE_NOTE
    # Match NUL-terminated paths and Git modes, not merely the resulting app binary.
    raw = subprocess.check_output(["git", "diff", "--raw", "-z", "--no-abbrev", "--no-renames", "--no-ext-diff",
                                   oid(base), oid(tested), "--"])
    require(raw.endswith(b"\0"), "zero or unreadable delta")
    fields = raw[:-1].split(b"\0")
    require(len(fields) % 2 == 0, "malformed git delta")
    if not any(PRODUCT.fullmatch(p) or TEST_SOURCE.fullmatch(p) for p in fields[1::2]):
        raise ReceiptIneligible("no_product_delta")
    for header, path in zip(fields[::2], fields[1::2]):
        mode0, mode1, _, _, change = header.split()
        require((mode0, mode1, change) in {(b":100644", b"100644", b"M"), (b":000000", b"100644", b"A")}
                and (path in NOTES or NATIVE_NOTE.fullmatch(os.fsdecode(path))
                     or PRODUCT.fullmatch(path) or TEST_SOURCE.fullmatch(path)),
                "batch changes workflow, test infrastructure, dependencies or file type")


def batch_record(out, plan):
    """Only the first, complete, unsplit auto-batch group can publish a receipt."""
    env = os.environ
    try:
        base, tested, tree = (oid(plan[k]) for k in ("base", "combined_commit", "combined_tree"))
        members = [{"pr": number(m["pr"]), "head": oid(m["head"])} for m in plan["ordered_members"]]
        require(1 <= len(members) <= 4 and len({m["pr"] for m in members}) == len(members)
                and len({m["head"] for m in members}) == len(members)
                and plan["repository"] == REPO and env["GITHUB_REPOSITORY"] == REPO
                and env["GITHUB_REF"] == "refs/heads/main" and env["GITHUB_SHA"] == base and env["MILES_BATCH"] == "true"
                and env.get("MILES_SIMULATOR_CACHE") and env.get("MILES_ADAPTIVE") == "true"
                and env["GITHUB_WORKFLOW_REF"] == f"{REPO}/.github/workflows/{BATCH_WORKFLOW}@refs/heads/main"
                and not (out / "reused-run").exists() and not (out / "reused-run").is_symlink(), "not a complete auto-batch")
        product_delta(base, tested)
        paths = [out / name for name in ("summary.json", "xcodebuild.log")]
        require(all(p.is_file() and not p.is_symlink() for p in paths), "missing original XCTest output")
        with paths[1].open(errors="replace") as log:
            skipped = validate(read_json(paths[0]), log, inventory())
        stamp = inputs(tested)
        require(stamp["tree"] == tree, "batch checkout differs")
        receipt = dict(version=2, kind="auto-batch", base=base, merge=tested, inputs=stamp,
                       run=number(int(env["GITHUB_RUN_ID"])), attempt=number(int(env["GITHUB_RUN_ATTEMPT"])),
                       members=members, skipped=skipped)
        with (Path(env["RUNNER_TEMP"]) / BATCH_FILE).open("x") as stream:
            json.dump(receipt, stream)
        with open(env["GITHUB_OUTPUT"], "a") as output:
            print("offline_batch=true", file=output)
    except ReceiptIneligible as error:
        print(f"批次不在主线复用范围（{error}），主线须独立验证。")
    except Exception as error:
        print(f"::warning::批次回执核验未完成（{type(error).__name__}），主线须独立验证。")


class BatchAttemptChanged(ValueError):
    """The authoritative run no longer proves the attempt we read."""


def batch_receipt(run, commits, tree, get=api, check_delta=product_delta):
    rid, attempt = number(run["id"]), number(run["run_attempt"])
    base = oid(run["head_sha"])
    require(base in commits[1:5] and run["head_branch"] == "main"
            and run["event"] in ("workflow_dispatch", "workflow_run", "schedule")
            and run["path"] == f".github/workflows/{BATCH_WORKFLOW}"
            and run["status"] == "completed" and run["conclusion"] == "success"
            and trusted_source(run), "untrusted batch run")
    jobs = get(f"actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    job, = [j for j in jobs if j["name"] == "native"]
    require(job["run_id"] == rid and job.get("run_attempt", attempt) == attempt and job["head_sha"] == base
            and job["status"] == "completed" and job["conclusion"] == "success"
            and {BATCH_TEST_STEP, BATCH_UPLOAD_STEP} <=
            {s["name"] for s in job["steps"] if s["conclusion"] == "success"}, "batch native gate incomplete")
    name = f"{BATCH_ARTIFACT}-{attempt}"
    item, = get(f"actions/runs/{rid}/artifacts?name={name}")["artifacts"]
    require(item["name"] == name and item["expired"] is False and 0 < item["size_in_bytes"] < 65536,
            "missing or expired batch proof")
    proof = read_receipt(get(f"actions/artifacts/{number(item['id'])}/zip", True), BATCH_FILE)
    require(proof["version"] == 2 and proof["kind"] == "auto-batch" and proof["run"] == rid
            and proof["attempt"] == attempt and proof["base"] == base
            and proof["inputs"]["tree"] == oid(tree) and proof["skipped"] in ([], [WIDGET])
            and oid(proof["merge"]) != base, "batch receipt did not test this final tree")
    members = proof["members"]
    depth = commits.index(base)
    require(len(members) == depth and len({number(m["pr"]) for m in members}) == depth
            and len({oid(m["head"]) for m in members}) == depth, "different batch length or members")
    for i in range(depth):
        check_delta(commits[i + 1], commits[i])
    # GitHub's merge association proves that the tested ordered member heads
    # actually landed; neither per-head status nor the candidate's own claim is enough.
    for commit, member in zip(reversed(commits[:depth]), members):
        pr, = get(f"commits/{oid(commit)}/pulls")
        require(pr["merged_at"] and pr["merge_commit_sha"] == commit and pr["number"] == member["pr"]
                and pr["head"]["sha"] == member["head"] and pr["base"]["ref"] == "main"
                and all(local_repository(pr[k]["repo"]) for k in ("base", "head")), "batch member not merged as tested")
    # A rerun may have started while reading the attempt-specific job/artifact.
    # Recheck the authoritative run at the end, not its old successful attempt.
    try:
        newest = get(f"actions/runs/{rid}")
        same = (all(newest[k] == run[k] for k in (
                    "id", "run_attempt", "head_sha", "head_branch", "event", "path", "status", "conclusion"))
                and trusted_source(newest))
    except Exception as error:
        raise BatchAttemptChanged("batch attempt no longer available") from error
    if not same:
        raise BatchAttemptChanged("batch attempt changed")
    return proof


def cancelled_wake(run):
    # Limit this exception to the automatic notification, never a dispatch or rerun.
    return (run.get("status") == "completed" and run.get("conclusion") == "cancelled"
            and run.get("event") in ("workflow_run", "schedule") and run.get("head_branch") == "main"
            and run.get("path") == f".github/workflows/{BATCH_WORKFLOW}"
            and type(run.get("run_attempt")) is int and run["run_attempt"] == 1 and trusted_source(run))


def verify_empty_wakes(wakes, candidate, runs, get):
    # Pay for the job lookups only after finding an otherwise exact receipt.
    # Even an interrupted select job is not an empty wake.
    require(len(wakes) <= 16, "too many cancelled batch notifications")

    def snapshot(items):
        # Recheck the receipt and every newer run on this base together. A
        # rerun, disappearance, or new failure during these reads blocks reuse.
        return sorted((number(r["id"]), number(r["run_attempt"]), r["head_branch"], r["event"],
                       r["path"], r["status"], r["conclusion"], trusted_source(r))
                      for r in items if r["head_sha"] == candidate["head_sha"] and r["id"] >= candidate["id"])

    before = snapshot(runs)
    require(len({item[0] for item in before}) == len(before), "ambiguous batch runs")
    deadline = time.monotonic() + 30
    # Scheduled wakes must also remain empty on a second attempt-specific read.
    for wake in [*wakes, *(w for w in wakes if w["event"] == "schedule")]:
        jobs = get(f"actions/runs/{number(wake['id'])}/attempts/1/jobs?per_page=100")
        require(type(jobs.get("total_count")) is int and jobs["total_count"] == 0
                and jobs.get("jobs") == [], "cancelled notification may have started")
        require(time.monotonic() < deadline, "notification lookup budget exhausted")
    require(before == snapshot(get(BATCH_RUNS)["workflow_runs"]), "batch runs changed during wake checks")
    require(time.monotonic() < deadline, "notification lookup budget exhausted")
    print(f"复查 {len(wakes)} 次未启动任何作业的自动唤醒，继续核对主线环境与完整清单。")


def find_batch(commits, tree, get=api, check_delta=product_delta):
    require(2 <= len(commits) <= 5 and len(set(commits)) == len(commits), "no recent integration chain")
    # The API shows the newest attempt of each run. Bound API load. An unavailable
    # or ambiguous lookup is only a cache miss, never proof of validation.
    runs = get(BATCH_RUNS)["workflow_runs"]
    # Empty wakes and inspections can swamp the recent runs. Use the artifact
    # index only to narrow the lookup, never as evidence. Still process newer
    # cancellations/failures in order and re-read the exact attempt below.
    indexed = {}
    blocked = set()
    cancelled = {}
    checked = 0
    for run in sorted(runs, key=lambda item: number(item["id"]), reverse=True):
        base = run.get("head_sha")
        if base not in commits[1:] or base in blocked:
            continue
        if cancelled_wake(run):
            cancelled.setdefault(base, []).append(run)
            continue
        if run.get("status") != "completed" or run.get("conclusion") not in ("success", "skipped"):
            print("批次回执受较新的未完成、失败或未获豁免的取消记录阻挡。")
            # Be conservative about a newer unfinished or failed batch on the same base.
            blocked.add(base)
            continue
        if len(runs) > 8:
            name = f"{BATCH_ARTIFACT}-{number(run['run_attempt'])}"
            if name not in indexed:
                require(len(indexed) < 4, "too many distinct attempts")
                entries = get(f"actions/artifacts?name={name}&per_page=100")["artifacts"]
                indexed[name] = {item["workflow_run"]["id"] for item in entries if item["name"] == name}
            if run["id"] not in indexed[name]:
                continue
        checked += 1
        require(checked <= 8, "batch lookup budget exhausted")
        try:
            proof = batch_receipt(run, commits, tree, get, check_delta)
        except BatchAttemptChanged as error:
            print(f"批次回执未命中（{miss_reason(error)}）。")
            blocked.add(base)
            continue
        except Exception as error:
            print(f"批次候选未命中（{miss_reason(error)}）。")
            # A successful empty-queue wake or a distinct group on the same
            # base has no matching receipt and must not hide the tested group.
            continue
        if base in cancelled:
            verify_empty_wakes(cancelled[base], run, runs, get)
        return proof
    raise ValueError("no eligible exact auto-batch receipt")


def fetch():
    env = os.environ
    try:
        require(env["GITHUB_EVENT_NAME"] == "push" and env["GITHUB_REF"] == "refs/heads/main"
                and env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_RUN_ATTEMPT"] == "1",
                "not a first main push")
        sha, base = env["GITHUB_SHA"], env["PUSH_BEFORE"]
        chain = git("rev-list", "--first-parent", "--max-count=5", "HEAD").splitlines()
        require(chain and chain[0] == oid(sha) and oid(base) in chain[1:], "moved base")
        tree = git("rev-parse", "HEAD^{tree}")
        try:
            require(chain[1] == base, "not one main merge")
            proof = candidate(sha, base, tree)
        except Exception as error:
            print(f"独立回执未命中（{miss_reason(error)}），继续核对批次。")
            proof = find_batch(chain, tree)
        path = Path(env["RUNNER_TEMP"]) / ("prior-" + env["GITHUB_RUN_ID"] + ".json")
        with path.open("x") as f:
            json.dump(proof, f)
        with open(env["GITHUB_ENV"], "a") as f:
            print("MILES_PRIOR_RECEIPT=" + str(path), file=f)
    except Exception as error:
        print(f"主线回执未命中（{miss_reason(error)}），保留完整回归。")


def promotion():
    env = os.environ
    if (env.get("GITHUB_EVENT_NAME"), env.get("GITHUB_REF"), env.get("GITHUB_REPOSITORY")) != (
            "push", "refs/heads/main", REPO) or not env.get("MILES_PRIOR_RECEIPT"):
        return None
    try:
        path = Path(env["MILES_PRIOR_RECEIPT"])
        require(path.is_file() and not path.is_symlink(), "unexpected main receipt")
        proof = read_json(path)
        if proof.get("kind") == "auto-batch":
            require(path == Path(env["RUNNER_TEMP"]) / ("prior-" + env["GITHUB_RUN_ID"] + ".json"),
                    "unexpected batch receipt path")
        current = inputs()
        if proof["inputs"] == current and sample() <= inventory():
            return number(proof["run"])
        # Only expose known field names. A mismatch never changes the full gate.
        reason = next((key for key in current if proof["inputs"].get(key) != current[key]),
                      "receipt_schema_or_sample")
        print(f"主线回执未命中（{reason}），保留完整回归。")
    except Exception as error:
        print(f"Input check unavailable ({type(error).__name__}), running full XCTest.")
    return None


def record(out):
    reused = out / "reused-run"
    with (out / "xcodebuild.log").open(errors="replace") as log:
        skipped = validate(read_json(out / "summary.json"), log, sample() if reused.exists() else inventory())
    env = os.environ
    if reused.exists():
        rid = number(int(reused.read_text()))
        with open(env["GITHUB_OUTPUT"], "a") as f:
            print(f"reused={rid}", file=f)
        with open(env["GITHUB_STEP_SUMMARY"], "a") as f:
            print(f"同树完整离线回归 [运行 {rid}](https://github.com/{REPO}/actions/runs/{rid})，"
                  f"本次重新验证冒烟与组件用例，跳过 {len(skipped)} 项。不能作为发布证明。", file=f)
    elif env["GITHUB_EVENT_NAME"] == "pull_request":
        try:
            pr = read_json(Path(env["GITHUB_EVENT_PATH"]))["pull_request"]
            base, head = oid(pr["base"]["sha"]), oid(pr["head"]["sha"])
            merge = oid(env["GITHUB_SHA"])
            require(git("show", "-s", "--format=%H %P", "HEAD").split() == [merge, base, head], "not PR merge")
            proof = dict(version=1, inputs=inputs(), run=int(env["GITHUB_RUN_ID"]),
                         attempt=int(env["GITHUB_RUN_ATTEMPT"]), pr=pr["number"],
                         base=base, head=head, merge=merge, skipped=skipped)
            (out / "offline-receipt.json").write_text(json.dumps(proof))
            with open(env["GITHUB_OUTPUT"], "a") as f:
                print("receipt=true", file=f)
        except Exception as error:
            print(f"Cannot promote this result ({type(error).__name__}), main must test independently.")


if __name__ == "__main__":
    if sys.argv[1:] == ["fetch"]:
        fetch()
    elif len(sys.argv) == 3 and sys.argv[1] == "record-batch":
        batch_record(Path(sys.argv[2]), json.load(sys.stdin))
    else:
        record(Path(sys.argv[1]))

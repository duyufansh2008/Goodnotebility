"""Compare mainline history, optional GitHub timings and isolated merge replays."""
import argparse
from collections import Counter
from datetime import datetime, timezone
from itertools import combinations
import json
from math import ceil
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import tempfile

from sources import PRODUCTS, category, commit, git, github, inventory, locations, project_path, read_tree

PR_NUMBER = re.compile(r"(?:[(（]#(\d+)[)）]|^(?:Merge pull request|合并) #(\d+))")


def sample(base, limit):
    rows = []
    for line in git("log", "--first-parent", "--format=%H %P%x09%s", base).splitlines():
        revisions, title = line.split("\t", 1)
        sha, *parents = revisions.split()
        matches = PR_NUMBER.findall(title)
        if not parents or not matches:
            continue
        files = git("diff", "--no-renames", "--name-only", "-z", parents[0], sha, "--").split("\0")[:-1]
        if not any(p.startswith(PRODUCTS) and not p.endswith(".md") for p in files):
            continue
        rows.append({"number": int("".join(matches[-1])), "merge": sha, "parent": parents[0],
                     "head": parents[1] if len(parents) == 2 else None, "files": files})
        if len(rows) >= limit:
            break
    return rows


def enrich(rows):
    """Match the exact merged object. Never follow an untrusted fork or arbitrary URL."""
    for start in range(0, len(rows), 20):
        group = rows[start:start + 20]
        fields = "".join("""
            p%d: pullRequest(number:%d) {
              headRefOid createdAt mergedAt mergeCommit {oid} author {login}
              isCrossRepository headRepository {nameWithOwner}
              commits(last:1) {nodes {commit {statusCheckRollup {contexts(first:100) {
                totalCount nodes {
                  ... on CheckRun {name conclusion completedAt detailsUrl}
                  ... on StatusContext {context state createdAt targetUrl description}
                }
              }}}}}
            }""" % (i, r["number"]) for i, r in enumerate(group))
        repo = github("""query($owner:String!, $repo:String!) {
            repository(owner:$owner, name:$repo) {nameWithOwner owner {login} %s}
        }""" % fields)
        for i, row in enumerate(group):
            pr = repo["p" + str(i)]
            if not pr or (pr["mergeCommit"] or {}).get("oid") != row["merge"]:
                continue
            row.update(created=pr["createdAt"], merged=pr["mergedAt"])
            if (not pr["isCrossRepository"] and (pr["author"] or {}).get("login") == repo["owner"]["login"]
                    and (pr["headRepository"] or {}).get("nameWithOwner") == repo["nameWithOwner"]):
                row.update(head=pr["headRefOid"], repository=repo["nameWithOwner"])
            checks = pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]
            if checks and checks["contexts"]["totalCount"] <= len(checks["contexts"]["nodes"]):
                row["checks"] = checks["contexts"]["nodes"]


def distribution(values):
    return {"samples": len(values), "median": median(values) if values else None,
            "min": min(values, default=None), "max": max(values, default=None),
            "p90": sorted(values)[ceil(.9 * len(values)) - 1] if len(values) >= 10 else None}


def seconds(start, end):
    return int((datetime.fromisoformat(end.replace("Z", "+00:00"))
                - datetime.fromisoformat(start.replace("Z", "+00:00"))).total_seconds())


def overlap(rows, concurrent=False):
    total, intersect, independent_notes = 0, 0, 0
    shared = Counter()
    for a, b in combinations(rows, 2):
        if concurrent and max(a["created"], b["created"]) >= min(a["merged"], b["merged"]):
            continue
        total += 1
        paths = set(a["files"]) & set(b["files"])
        intersect += bool(paths)
        shared.update(paths)
        independent_notes += any(category(p) != "日志" for p in paths)
    return {"pairs": total, "shared": intersect, "ratio": intersect / total if total else None,
            "replay_independent_notes": independent_notes, "common_paths": dict(shared.most_common(20))}


def project(base, target, rows):
    """Estimate path overlap on the same sample, never modify the recorded PR results."""
    paths = set(git("diff", "--no-renames", "--name-only", "-z", base, target, "--", "ios").split("\0"))
    old, new = locations(base), locations(target)
    estimates, evidence = [], []
    for row in rows:
        files = set()
        for path in row["files"]:
            if path not in paths or not path.endswith((".swift", ".xcstrings")):
                files.add(path)
                continue
            mapped, unknown = project_path(row["parent"], row["merge"], path, old, new)
            files.update(mapped)
            evidence.append({"pr": row["number"], "original": path, "estimated": mapped,
                             "unresolved": unknown})
        estimates.append(dict(row, files=sorted(files)))
    timed = [r for r in estimates if r.get("created") and r.get("merged")]
    return {"target": target, "overlap": overlap(estimates),
            "concurrent": overlap(timed, True) if timed else None, "evidence": evidence}


def replay(base, rows):
    """First-parent synchronizations only. Keep all generated trees outside the checkout."""
    main = set(git("rev-list", "--first-parent", base).splitlines())
    objects = str(Path(git("rev-parse", "--git-path", "objects").strip()).resolve())
    counts, conflicts, missing = {}, [], []
    with tempfile.TemporaryDirectory() as directory:
        subprocess.run(["git", "init", "--quiet", "--bare", directory], check=True)
        env = dict(os.environ, GIT_ALTERNATE_OBJECT_DIRECTORIES=objects, GIT_TERMINAL_PROMPT="0")

        def run(*args):
            return subprocess.run(["git", *args], cwd=directory, env=env, text=True, capture_output=True)

        absent = {r["head"] for r in rows if r.get("repository") and run("cat-file", "-e", r["head"]).returncode}
        if absent:
            repo = next(r["repository"] for r in rows if r.get("repository"))
            if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo) or not all(re.fullmatch("[a-f0-9]{40}", h) for h in absent):
                raise ValueError("无效的历史来源")
            run("fetch", "--no-write-fetch-head", "--no-tags", "--no-recurse-submodules",
                "https://github.com/" + repo + ".git", *sorted(absent))
        for row in rows:
            head, number = row["head"], row["number"]
            if not head:
                missing.append(number)
                continue
            history = run("rev-list", "--parents", "--first-parent", head, "--not", row["parent"])
            if history.returncode:
                missing.append(number)
                continue
            counts[number] = 0
            for line in history.stdout.splitlines():
                parts = line.split()
                if len(parts) != 3 or parts[2] not in main:
                    continue
                sha, first, second = parts
                counts[number] += 1
                result = run("merge-tree", "--write-tree", "--name-only", "-z", first, second)
                if result.returncode == 0:
                    continue
                paths = result.stdout.split("\0\0", 1)[0].split("\0")[1:]
                if result.returncode != 1 or not paths:
                    raise RuntimeError("无法回放 " + sha + "，检查 Git 版本和历史完整性")
                conflicts.append({"number": number, "sha": sha, "files": paths})
    total = sum(counts.values())
    return {"inspected": len(counts), "unavailable": missing, "syncs": total,
            "multiple_sync_prs": sum(n > 1 for n in counts.values()),
            "synced_prs": sum(n > 0 for n in counts.values()), "conflicts": conflicts,
            "conflict_ratio": len(conflicts) / total if total else None,
            "notes_only": sum(all(category(p) == "日志" for p in c["files"]) for c in conflicts)}


UI_CASE = re.compile(
    r"Test Case '-\[MilesWriteUITests\.(\w+) (test\w+)\]' "
    r"(?:started\.|passed \((\d+(?:\.\d+)?) seconds\)\.)"
)
ELAPSED = re.compile(r"t =\s*(\d+(?:\.\d+)?)s\s+(.*)")


def ui_case_timings(text):
    """Keep only paired XCTest clock readings inside one complete UI case."""
    active = idle = None
    delays = []
    for line in text.splitlines():
        if "Test Case '" in line:
            case = UI_CASE.search(line)
            name = f"{case[1]}/{case[2]}" if case else None
            if case and case[3] and active == name:
                yield {"case": name, "case_seconds": float(case[3]),
                       "intervals": len(delays), "seconds": round(sum(delays), 3)}
            active = name if case and not case[3] else None
            idle, delays = None, []
        elif active and (event := ELAPSED.search(line)):
            stamp, detail = float(event[1]), event[2]
            if (idle is not None and stamp > idle
                    and detail.startswith("App animations complete notification not received")):
                delays.append(stamp - idle)
            idle = stamp if detail.strip() == "Wait for bar.miles.MilesWrite to idle" else None


def log_metrics(text, *, include_cases=False):
    """Extract only aggregate fields. Never write or print raw job logs."""
    fields = {}
    if match := re.search(r"(?m)^\S+Z XCTest (full|changed): ", text):
        fields["scope"] = match[1]
    if match := re.search(r"git log -1 --format=%H\s+\S+Z ([a-f0-9]{40})\b", text):
        fields["checkout"] = match[1]
    if "Reusing simulator DerivedData" in text:
        if match := re.search(r"native-phase 模拟器编译 start=([\d.]+) end=([\d.]+) status=0", text):
            fields["warm_build_seconds"] = round(float(match[2]) - float(match[1]), 3)
    counts = re.findall(r"(?:合计|iPad )核对 (\d+) 项，(?:实际)?通过 (\d+) 项，跳过 (\d+) 项", text)
    if counts:
        total, passed, skipped = map(int, counts[-1])
        fields.update(total=total, passed=passed, skipped=skipped)
    if match := re.search(r"界面 XCTest 实际重叠 ([\d.]+) 秒", text):
        fields["ui_overlap_seconds"] = float(match[1])
    cases = list(ui_case_timings(text))
    if include_cases and cases:
        fields["ui_cases"] = cases
    if waits := [case for case in cases if case["intervals"]]:
        fields["animation_waits"] = waits
    return fields


def job_text(path):
    # Xcode and Actions emit ANSI sequences. Capture bytes in the pipe only:
    # no raw job text, including errors, may be forwarded to the CI terminal.
    command = ["gh", "api", path + "/logs"]
    flag = "--allow-escape-sequences"
    try:
        raw = subprocess.check_output([*command, flag], stderr=subprocess.PIPE)
    except subprocess.CalledProcessError as error:
        if b"unknown flag: --allow-escape-sequences" not in (error.stderr or b""):
            raise
        raw = subprocess.check_output(command, stderr=subprocess.PIPE)
    return re.sub(r"\x1b\[[0-9;]*m", "", raw.decode(errors="replace"))


def ui_intervals(text):
    # Actions may flush a whole suite at once. Use the suite's local clock,
    # never log delivery times, and keep gaps between separate invocations.
    pattern = re.compile(r"Test Suite 'MilesWriteUITests\.xctest' (started|passed|failed) at (.+?)\.$")
    windows = []
    start = None
    for line in text.splitlines():
        marker = pattern.search(line.strip())
        if not marker:
            continue
        try:
            stamp = datetime.fromisoformat(marker[2])
        except ValueError:
            return None
        if stamp.tzinfo is not None:
            return None
        if marker[1] == "started" and start is None and (not windows or stamp >= windows[-1][1]):
            start = stamp
        elif marker[1] == "passed" and start is not None and stamp > start:
            windows.append((start, stamp))
            start = None
        else:
            return None
    return windows if windows and start is None else None


# Batch logs can contain multiple candidate combinations. Their final test
# count or checkout alone cannot identify the verified tree.
AUTO_BATCH = "iOS 自动批量回归"
TEST_STEPS = {"simulator": "Test on iPad simulator",
              "ui-peer": "在一号 iPad 上执行设置界面分片",
              "native": "验证临时组合，按需定位失败"}


def record_step(row, job):
    """Split job time at a unique executed validation step, never at a skipped step."""
    name = TEST_STEPS.get(row["name"])
    if not name:
        return
    candidates = [s for s in job.get("steps", []) if s["name"] == name
                  and s["status"] == "completed" and s.get("conclusion") in ("success", "failure")
                  and s.get("started_at") and s.get("completed_at")]
    if len(candidates) != 1:
        return
    step = candidates[0]
    times = (row["start"], step["started_at"], step["completed_at"], row["end"])
    parts = [seconds(a, b) for a, b in zip(times, times[1:])]
    if min(parts) >= 0 and sum(parts) == row["run_seconds"]:
        row.update(before_step_seconds=parts[0], validation_step_seconds=parts[1], after_step_seconds=parts[2])


WEB_CHECKS = "Web, server and shared resources"


def web_metrics(job, log):
    passed = {s["name"] for s in job.get("steps", ()) if s.get("conclusion") == "success"}
    if "Verify shared resources" not in passed:
        return {}
    web = "Check the current and previous renderers in parallel" in passed
    server = "Verify the server and native assistant contract" in passed
    group = "web-server" if web and server else "web" if web else "server" if server else "shared"
    fields = dict(scope=group)
    if "最小环境对照耗时" in log:
        fields["preparation"] = "compare"
    elif group == "shared" and "四项共享资源检查通过，无需复制依赖树。" in log:
        fields["preparation"] = "minimal"
    elif "Web 依赖准备耗时" in log:
        fields["preparation"] = "full"
    if web:
        grouped = "Verify offline editing and home in isolated browser contexts" in passed
        separate = "Run node tests/ui/board-home.mjs" in passed
        if separate and (grouped or "Run bun run test:smoke" in passed):
            fields["browser_mode"] = "separate"
        elif grouped and not separate:
            fields["browser_mode"] = "combined"
        timings = re.findall(r"(?m)^\S+Z (chromium|webkit) (launch|smoke|home) elapsed ms (\d+)\s*$", log)
        values = {engine + "_" + stage: int(ms) for engine, stage, ms in timings}
        if len(values) == len(timings) == 6:
            fields["browser_ms"] = values
    return fields


def flow_metrics(jobs, pairs):
    # Keep estimates scoped to explicitly selected jobs, never extrapolate to the whole repository.
    buckets = {}
    for row in jobs.values():
        if row["status"] != "success" or "run_seconds" not in row or "wait_seconds" not in row:
            continue
        key = "/".join(str(row.get(k, "-")) for k in ("name", "scope", "preparation", "browser_mode"))
        group = buckets.setdefault(key, {"run_seconds": [], "wait_seconds": []})
        for field in group:
            group[field].append(row[field])
    overlaps = []
    for pair in pairs:
        a, b = (jobs[key] for key in pair["jobs"])
        if ({a["name"], b["name"]} == {"ui-peer", "simulator"} and pair["ui_seconds"] is not None
                and (a["run"], a["attempt"]) == (b["run"], b["attempt"])):
            overlaps.append(pair["ui_seconds"])
    peers = [r for r in jobs.values() if r["name"] == "ui-peer" and "run_seconds" in r]
    return dict(groups={key: {k: distribution(v) for k, v in group.items()} for key, group in buckets.items()},
                peer_jobs=len(peers), expired=sum(r.get("expired", False) for r in peers),
                peer_unclassified=sum(not r.get("expired") and "ui_seconds" not in r for r in peers),
                same_attempt_ui_overlap_seconds=distribution(overlaps))


def compare_jobs(ids, *, clock=lambda: datetime.now(timezone.utc)):
    if not all(re.fullmatch("[1-9][0-9]*", item) for item in ids):
        raise ValueError("需要数字作业编号")
    jobs, intervals, pairs = {}, {}, []
    for item in dict.fromkeys(ids):
        path = "repos/{owner}/{repo}/actions/jobs/" + item
        job = json.loads(subprocess.check_output(["gh", "api", path]))
        batch = job["name"] == "native" and job.get("workflow_name") == AUTO_BATCH
        web = job["name"] == "verify" and job.get("workflow_name") == WEB_CHECKS
        if not web and not batch and job["name"] not in {"simulator", "ui-peer", "verify-device", "ui-ready"}:
            raise ValueError("只支持原生验证和网页核验作业")
        row = jobs[item] = dict(run=job["run_id"], attempt=job["run_attempt"], name=job["name"],
                                status=job["conclusion"] or job["status"])
        if batch:
            row["batch"] = True
        if job["status"] == "queued":
            observed = clock().isoformat(timespec="seconds")
            age = seconds(job["created_at"], observed)
            if age >= 0:
                row.update(observed_at=observed, queued_so_far_seconds=age)
        if job["status"] not in ("in_progress", "completed") or not job["runner_id"] or not job["started_at"]:
            continue  # GitHub may prefill started_at even on queued jobs.
        row.update(runner=job["runner_id"], start=job["started_at"], end=job["completed_at"],
                   wait_seconds=seconds(job["created_at"], job["started_at"]))
        if not row["end"]:
            continue
        row["run_seconds"] = seconds(row["start"], row["end"])
        record_step(row, job)
        if row["status"] == "success" and (web or row["name"] in TEST_STEPS):
            try:
                log = job_text(path)
                if web:
                    row.update(web_metrics(job, log))
                    continue
                if row["name"] == "ui-peer" and any(message in log for message in (
                        "一号排队期间分片已过期或被收回", "分片已过接手时间或已由二号收回")):
                    row["expired"] = True
                if not batch:
                    row.update(log_metrics(log, include_cases=True))
                if windows := ui_intervals(log):
                    intervals[item] = windows
                    row["ui_seconds"] = round(sum((b - a).total_seconds() for a, b in windows), 3)
            except subprocess.CalledProcessError:
                row["unavailable"] = True
    for a, b in combinations((item for item, row in jobs.items() if row.get("end")), 2):
        x, y = jobs[a], jobs[b]
        active = max(0, seconds(max(x["start"], y["start"]), min(x["end"], y["end"])))
        ui = None
        if a in intervals and b in intervals:
            ui = round(sum(max(0, (min(j, end) - max(i, k)).total_seconds())
                           for i, j in intervals[a] for k, end in intervals[b]), 3)
            if ui > active + 1 or (ui and x["runner"] == y["runner"]):
                ui = None  # Clock inconsistency or replayed output.
        pairs.append(dict(jobs=[a, b], job_seconds=active, ui_seconds=ui))
    return dict(jobs=jobs, pairs=pairs, metrics=flow_metrics(jobs, pairs))


def simulator_job(number, job_id):
    path = "repos/{owner}/{repo}/actions/jobs/" + job_id
    row = {"number": number, "job": job_id}
    try:
        job = json.loads(subprocess.check_output(["gh", "api", path]))
        row["wait_seconds"] = seconds(job["created_at"], job["started_at"])
        row["run_seconds"] = seconds(job["started_at"], job["completed_at"])
        row.update(log_metrics(job_text(path)))
    except subprocess.CalledProcessError:
        row["unavailable"] = True
    return row


def delivery(rows, jobs):
    valid = [r for r in rows if r.get("created") and r.get("merged")]
    durations = [seconds(r["created"], r["merged"]) for r in valid]
    acceptance, batches, simulations = [], {}, []
    for row in valid:
        finished = []
        for check in row.get("checks", []):
            if check.get("context") == "iOS 批量回归" and check["state"] == "SUCCESS":
                finished.append(check["createdAt"])
                if match := re.search(r"\[([\d, ]+)\]", check["description"] or ""):
                    batches[check["targetUrl"], match[1]] = len(match[1].split(","))
            if check.get("name") in ("simulator", "ui-peer", "verify-device", "build", "verify") and check["conclusion"] == "SUCCESS":
                finished.append(check["completedAt"])
                if jobs and check["name"] == "simulator":
                    if match := re.search(r"/job/(\d+)$", check["detailsUrl"] or ""):
                        simulations.append(simulator_job(row["number"], match[1]))
        if finished and max(finished) <= row["merged"]:
            acceptance.append(seconds(max(finished), row["merged"]))
    span = seconds(min(r["merged"] for r in valid), max(r["merged"] for r in valid)) if valid else 0
    scopes = Counter(s["scope"] for s in simulations if "scope" in s)
    full = [s["checkout"] for s in simulations if s.get("scope") == "full" and "checkout" in s]
    return {"concurrent": overlap(valid, True), "lifetime_seconds": distribution(durations),
            "merge_intervals_per_day": (len(valid) - 1) * 86400 / span if span else None,
            "check_to_merge_seconds": distribution(acceptance),
            "batches": len(batches), "mean_members": sum(batches.values()) / len(batches) if batches else None,
            "simulator_wait_seconds": distribution([s["wait_seconds"] for s in simulations if "wait_seconds" in s]),
            "simulator_run_seconds": distribution([s["run_seconds"] for s in simulations if "run_seconds" in s]),
            "animation_wait_seconds": distribution([w["seconds"] for s in simulations for w in s.get("animation_waits", [])]),
            "warm_build_seconds": distribution([s["warm_build_seconds"] for s in simulations if "warm_build_seconds" in s]),
            "scope_counts": dict(scopes), "full_ratio": scopes["full"] / sum(scopes.values()) if scopes else None,
            "identified_full_jobs": len(full),
            "repeated_full_ratio": 1 - len(set(full)) / len(full) if full else None, "jobs": simulations}


def display(result):
    print("基线", result["base"], "产品与测试 PR", len(result["sample"]))
    for key in ("hot_files", "large_files"):
        print(key)
        for path, count in result[key].items():
            print(" ", count, path)
    print("Swift 测试声明", result["swift_test_declarations"])
    print("推测模块依赖", len(result["dependencies"]), "条")
    if estimate := result.get("projection"):
        print("历史路径估算，仅供分析", estimate["target"])
        for label in ("overlap", "concurrent"):
            if counts := estimate[label]:
                print(label, "配对", counts["pairs"], "推测同文件", counts["shared"],
                      "同时采用独立日志", counts["replay_independent_notes"])
        for row in estimate["evidence"]:
            print("#" + str(row["pr"]), row["original"], "→", *row["estimated"], "未归属", row["unresolved"])
    for group in ("overlap", "delivery", "replay"):
        if group in result:
            print(group)
            for label, value in result[group].items():
                print(" ", label, len(value) if label in ("conflicts", "jobs") else value)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="HEAD")
    parser.add_argument("--limit", type=int, default=50)
    parser.add_argument("--github", action="store_true", help="read merged PR metadata using gh")
    parser.add_argument("--jobs", action="store_true", help="include online simulator job timings and logs")
    parser.add_argument("--compare-jobs", nargs="+", metavar="ID", help="compare native or Web Actions jobs instead of history")
    parser.add_argument("--conflicts", action="store_true", help="replay historical main syncs in a temporary Git object store")
    parser.add_argument("--replay-to", metavar="REF", help="estimate historical overlap after changing Swift and catalog paths")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if args.compare_jobs:
        report = compare_jobs(args.compare_jobs)
        if args.json:
            print(json.dumps(report, ensure_ascii=False, sort_keys=True))
        else:
            for job, row in report["jobs"].items():
                print(job, row["name"], row["status"], "排队秒数", row.get("wait_seconds", "未知"))
                for case in sorted(row.get("ui_cases", []), key=lambda c: -c["case_seconds"])[:5]:
                    print(" ", case["case"], case["case_seconds"], "秒，观测到动画等待", case["seconds"], "秒")
            for pair in report["pairs"]:
                print(*pair["jobs"], "作业交集秒数", pair["job_seconds"], "界面测试交集秒数",
                      pair["ui_seconds"] if pair["ui_seconds"] is not None else "未知")
        return
    if args.limit < 1:
        parser.error("limit 必须大于零")
    base = commit(args.base)
    rows = sample(base, args.limit)
    result = inventory(dict(read_tree(base)))
    del result["implementations"]
    paths = Counter(p for r in rows for p in r["files"])
    result.update(base=base, sample=[r["number"] for r in rows],
                  hot_files=dict(paths.most_common(25)), overlap=overlap(rows))
    if args.github or args.jobs:
        enrich(rows)
        result["delivery"] = delivery(rows, args.jobs)
    if args.conflicts:
        result["replay"] = replay(base, rows)
    if args.replay_to:
        result["projection"] = project(base, commit(args.replay_to), rows)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    else:
        display(result)


if __name__ == "__main__":
    main()

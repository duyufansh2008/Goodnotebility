"""Owner-side GitHub coordinator. Never check out PRs or execute their code."""
import datetime as dt
import io
import json
from pathlib import Path
import subprocess
import time
import zipfile

import batch_rules
import pr_scope

REPO = "duyufansh2008/Goodnotebility"
OWNER = REPO.split("/")[0]
REPO_ID = 1491332487
RUNS = f"https://github.com/{REPO}/actions/runs/"
BATCH = "iOS 批量回归"
DESCRIPTION = "简体中文说明检查"
QUIET = 300
OPTIONAL = {
    "Goodnotebility iOS": {"enqueue", "simulator", "verify-device", "build", "ui-ready", "ui-peer", "release"},
    "Web, server and shared resources": {"verify"},
}
QUERY = """
query($cursor:String) {
  viewer { login }
  repository(owner:"duyufansh2008",name:"Goodnotebility") {
    databaseId nameWithOwner ref(qualifiedName:"refs/heads/main"){target{oid}}
    pullRequests(first:30,after:$cursor,states:OPEN,baseRefName:"main"){
      pageInfo{hasNextPage endCursor}
      nodes{
        number updatedAt isDraft author{login} headRepository{databaseId nameWithOwner}
        mergeable mergeStateStatus reviewDecision headRefOid baseRefName title headRefName
        labels(first:50){pageInfo{hasNextPage} nodes{name}}
        latestOpinionatedReviews(first:50){pageInfo{hasNextPage} nodes{state updatedAt}}
        potentialMergeCommit{oid tree{oid} parents(first:2){totalCount nodes{oid}}}
        commits(last:1){nodes{commit{oid statusCheckRollup{state contexts(first:60){
          pageInfo{hasNextPage}
          nodes{
            ...on CheckRun{id name status conclusion completedAt checkSuite{status conclusion workflowRun{databaseId event workflow{name}}}}
            ...on StatusContext{id context state creator{login} createdAt targetUrl}
          }
        }}}}}
      }
    }
  }
}
"""


def api(path, *args, binary=False):
    endpoint = path if path == "graphql" else f"repos/{REPO}/{path}"
    body = subprocess.check_output(["gh", "api", endpoint, *args], timeout=35)
    return body if binary else json.loads(body)


def snapshot():
    rows, cursor, base = {}, [], None
    while True:
        result = api("graphql", "-f", "query=" + QUERY, *cursor)
        repo = result["data"]["repository"]
        current = repo["ref"]["target"]["oid"]
        if (result.get("errors") or result["data"]["viewer"]["login"] != OWNER
                or repo["databaseId"] != REPO_ID or repo["nameWithOwner"] != REPO
                or base not in (None, current)):
            raise ValueError("incomplete or inconsistent repository snapshot")
        base = current
        page = repo["pullRequests"]
        rows.update((p["number"], p) for p in page["nodes"])
        if not page["pageInfo"]["hasNextPage"]:
            return base, rows
        cursor = ["-f", "cursor=" + page["pageInfo"]["endCursor"]]


def timestamp(value):
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def green(pr):
    """Return the last activity time and evidence for a complete, green head."""
    reviews = pr["latestOpinionatedReviews"]
    if (pr["isDraft"] or pr["baseRefName"] != "main" or (pr["author"] or {}).get("login") != OWNER
            or pr["headRepository"] != dict(databaseId=REPO_ID, nameWithOwner=REPO)
            or pr["mergeable"] != "MERGEABLE" or pr["mergeStateStatus"] != "CLEAN"
            or pr["reviewDecision"] not in (None, "APPROVED") or reviews["pageInfo"]["hasNextPage"]
            or any(r["state"] == "CHANGES_REQUESTED" for r in reviews["nodes"])):
        return None
    commit = pr["commits"]["nodes"][-1]["commit"]
    rollup = commit["statusCheckRollup"]
    if (commit["oid"] != pr["headRefOid"] or not rollup or rollup["state"] != "SUCCESS"
            or rollup["contexts"]["pageInfo"]["hasNextPage"]):
        return None
    times = [pr["updatedAt"]] + [r["updatedAt"] for r in reviews["nodes"]]
    statuses, runs = {}, {}
    for c in rollup["contexts"]["nodes"]:
        if "context" in c:
            if c["state"] != "SUCCESS":
                return None
            times.append(c["createdAt"])
            if c["context"] in (DESCRIPTION, BATCH):
                if (c["creator"] or {}).get("login") != "github-actions":
                    return None
                statuses[c["context"]] = c["targetUrl"]
            continue
        suite = c["checkSuite"]
        if (c["status"] != "COMPLETED" or c["conclusion"] not in ("SUCCESS", "SKIPPED")
                or suite["status"] != "COMPLETED" or suite["conclusion"] != "SUCCESS"
                or not c["completedAt"]):
            return None
        times.append(c["completedAt"])
        run = suite["workflowRun"]
        if c["conclusion"] == "SKIPPED" and (not run or c["name"] not in OPTIONAL.get(run["workflow"]["name"], ())):
            return None
        if run and run["event"] == "pull_request":
            runs.setdefault(run["workflow"]["name"], {}).setdefault(run["databaseId"], {})[c["name"]] = c["conclusion"]
    if not statuses.get(DESCRIPTION) or not runs:
        return None
    # A draft and a later ready_for_review run can share a head SHA.
    latest = {name: (max(group), group[max(group)]) for name, group in runs.items()}
    return max(map(timestamp, times)), statuses.get(BATCH), latest


def files(number):
    diff = []
    for page in range(1, 31):
        items = api(f"pulls/{number}/files?per_page=100&page={page}")
        for item in items:
            if "previous_filename" in item:
                diff.append(("D", item["previous_filename"]))
            diff.append(({"added": "A", "removed": "D"}.get(item["status"], "M"), item["filename"]))
        if len(items) < 100:
            return diff
    raise ValueError("incomplete file list")


def simulator_only(run_id, head):
    """Read the actual plan for this run, never infer a Release exemption from Swift filenames."""
    jobs = api(f"actions/runs/{run_id}/jobs?filter=latest&per_page=100")
    plans = [job for job in jobs["jobs"] if job["name"] == "plan"]
    if len(plans) != 1 or jobs["total_count"] != len(jobs["jobs"]):
        return False
    plan = plans[0]
    return (plan["head_sha"] == head and plan["run_id"] == run_id and plan["conclusion"] == "success"
            and any(step["name"] == "确认独立选测无需重复设备构建" and step["conclusion"] == "success"
                    for step in plan["steps"]))


def coverage(diff, ticket, runs, pr):
    """Require the scheduled work itself, including path-specific jobs absent from a rollup."""
    if not diff:
        return False
    paths = {p for _, p in diff}
    lanes = {"ci"} if pr_scope.maintenance_only(diff) else pr_scope.scope(diff)
    jobs = {name: {job for job, state in checks.items() if state == "SUCCESS"}
            for name, (_, checks) in runs.items()}
    ios = jobs.get("Goodnotebility iOS", set())
    web = jobs.get("Web, server and shared resources", set())
    if not (ios | web | jobs.get("开发文档与源码入口", set()) | jobs.get("更新日志", set())):
        return False
    if any(p.startswith("changes/") for p in paths) and "notes" not in jobs.get("更新日志", set()):
        return False
    if not (ios or web) and any(p.endswith(".md") for p in paths) and "guides" not in jobs.get("开发文档与源码入口", set()):
        return False
    if lanes & pr_scope.WEB_CHECKS and "verify" not in web:
        return False
    if (lanes & (pr_scope.WEB_CHECKS | {"ci"}) or web) and "static" not in web:
        return False
    native = any(p.startswith("ios/") and not p.endswith(".md") or p in {
        "shared/tutor-prompts.json", ".github/workflows/ios.yml", "tools/ci/pr_scope.py",
        "tools/ci/mac-cache.sh", "tools/ci/mac_host_preflight.py"} for p in paths)
    if (native or ios or ticket) and "plan" not in ios:
        return False
    if ticket or "enqueue" in ios:
        # A label added after registration can make an ordinary batch a
        # singleton. choose() checks the exact verified group in that case.
        return bool(ticket and "enqueue" in ios and "simulator" in lanes
                    and batch_rules.policy(paths) == "batch" and all(s != "D" for s, _ in diff))
    if native and "simulator" in lanes:
        if "simulator" not in ios:
            return False
        if {"build", "verify-device"} & ios:
            return True
        # High-risk and urgent changes always require the device, even with
        # batching disabled. For everything else require the actual direct
        # route: current repository variables cannot prove an older plan.
        route = batch_rules.route({"base": {"ref": pr["baseRefName"]}, "draft": pr["isDraft"],
                                   "title": pr["title"], "head": {"ref": pr["headRefName"]},
                                   "labels": pr["labels"]["nodes"]}, diff, enabled=False)
        if route == "full" or pr["labels"]["pageInfo"]["hasNextPage"]:
            return False
        if "device" in lanes and not (
                any(p.startswith("ios/MilesWrite/") for p in paths)
                and all(p.startswith("docs/") or p.endswith((".swift", ".md")) for p in paths)
                and all(s == "M" for s, p in diff if p.startswith("ios/MilesWrite/"))):
            return False
        return simulator_only(runs["Goodnotebility iOS"][0], pr["headRefOid"])
    return not native or "device" not in lanes or bool({"build", "verify-device"} & ios)


def trusted(run):
    return (all(run[k]["id"] == REPO_ID and run[k]["full_name"] == REPO
                for k in ("repository", "head_repository"))
            and all(run[k]["login"] == OWNER for k in ("actor", "triggering_actor"))
            and run["status"] == "completed" and run["conclusion"] == "success")


def verified_runs(pr, runs):
    for workflow, (rid, _) in runs.items():
        run = api(f"actions/runs/{rid}")
        if workflow == "Goodnotebility iOS" and run.get("path") != ".github/workflows/ios.yml":
            return False
        if (not trusted(run) or run["event"] != "pull_request" or run["head_sha"] != pr["headRefOid"]
                or not any(p["number"] == pr["number"] and p["base"]["ref"] == "main"
                           and p["head"]["sha"] == pr["headRefOid"] for p in run["pull_requests"])):
            return False
    return True


def inspect_queue(base):
    # The existing trusted main workflow verifies native attempts, members and prefix trees.
    rid = api("actions/workflows/ios-auto-batch.yml/dispatches", "-f", "ref=main",
              "-f", "inputs[inspect]=true", "-F", "return_run_details=true")["workflow_run_id"]
    print("Inspect", RUNS + str(rid), flush=True)
    for _ in range(25):
        time.sleep(8)
        run = api(f"actions/runs/{rid}")
        if run["status"] == "completed":
            break
    if (not trusted(run) or run["id"] != rid or run["run_attempt"] != 1
            or run["path"] != ".github/workflows/ios-auto-batch.yml" or run["event"] != "workflow_dispatch"
            or run["head_branch"] != "main" or run["head_sha"] != base):
        raise ValueError("inspection unavailable or baseline changed")
    artifact, = api(f"actions/runs/{rid}/artifacts?name=ios-queue-v1")["artifacts"]
    if artifact["name"] != "ios-queue-v1" or artifact["expired"]:
        raise ValueError("missing queue snapshot")
    raw = api(f"actions/artifacts/{artifact['id']}/zip", binary=True)
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        if archive.getinfo("queue.json").file_size > 4_000_000:
            raise ValueError("invalid queue snapshot")
        return json.loads(archive.read("queue.json"))


def choose(queue, base, rows, ready, now):
    if (queue["schema"] != 1 or queue["repository"] != REPO or queue["main"] != base
            or not 0 <= now - queue["observed_at"] <= 120):
        return None
    batch = queue["batch"]
    state = batch["state"]
    if state in ("awaiting_merge", "integrating"):
        n = batch["next_pr"]
        step = queue["next"]
        order = batch["order"]
        i = batch["integrated"]
        members = {m["pr"]: m for m in batch["members"]}
        if (n not in ready or n != step["pr"] or n != order[i] or step["action"] != "confirm_authorization"
                or ready[n][1] != RUNS + str(batch["run"]) or step["head"] != rows[n]["headRefOid"]
                or step["tree"] != batch["expected_tree"] or step["tree"] != batch["trees"][i]
                or step["preview_source"] not in ("github", "github_rest", "pinned_merge_tree")
                or batch["result"]["passed"] != order):
            return None
        for number in order[i:]:
            evidence = green(rows[number]) if number in rows else None
            if not evidence or evidence[1] != ready[n][1] or number not in members:
                return None
            pr = rows[number]
            solo = pr["labels"]["pageInfo"]["hasNextPage"] or batch_rules.urgent(
                pr["title"], pr["headRefName"], [item["name"] for item in pr["labels"]["nodes"]])
            if pr["headRefOid"] != members[number]["head"] or solo != members[number]["solo"]:
                return None
        return n, step["tree"]
    if state not in ("completed", "failed", "invalidated") and not (
            state == "waiting" and batch.get("reason") == "no_plan"):
        return None
    if queue["ready"] or queue["next"]:
        return None
    for n in sorted(ready, key=lambda number: ready[number][0]):
        pr = rows[n]
        preview = pr["potentialMergeCommit"]
        if (not ready[n][1] and preview and preview["parents"]["totalCount"] == 2
                and [p["oid"] for p in preview["parents"]["nodes"]] == [base, pr["headRefOid"]]):
            return n, preview["tree"]["oid"]
    return None


def enabled():
    return api("actions/variables/MILES_AUTO_MERGE")["value"] == "true"


def main():
    if Path("STOP").exists():
        raise ValueError("paused for merge verification")
    base, rows = snapshot()
    active = {n: data for n, p in rows.items() if (data := green(p))}
    print(f"main={base[:12]} open={len(rows)} green={sorted(active)}", flush=True)
    # Start read-only inspection just before expiry. Never merge before expiry.
    possible = {n: data for n, data in active.items() if time.time() - data[0] >= QUIET - 55}
    if not possible or not enabled():
        return
    queue = inspect_queue(base)
    print("Queue", queue["batch"]["state"], queue["batch"].get("next_pr"), flush=True)
    selected = choose(queue, base, rows, possible, time.time())
    if not selected:
        return
    n, tree = selected
    last, ticket, runs = possible[n]
    if not coverage(files(n), ticket, runs, rows[n]) or not verified_runs(rows[n], runs):
        print(f"#{n} missing required checks or provenance")
        return
    time.sleep(max(0, last + QUIET + 1 - time.time()))
    if not enabled():
        return
    current, fresh = snapshot()
    now = time.time()
    ready = {k: data for k, data in possible.items() if k in fresh and now - data[0] >= QUIET
             and all(fresh[k][key] == rows[k][key]
                     for key in ("headRefOid", "title", "headRefName", "labels")) and green(fresh[k]) == data}
    if current != base or choose(queue, current, fresh, ready, now) != selected:
        return
    head = fresh[n]["headRefOid"]
    print(f"Squash #{n} {head} after {int(now-last)}s", flush=True)
    result = api(f"pulls/{n}/merge", "-X", "PUT", "-f", "sha=" + head, "-f", "merge_method=squash")
    if not result["merged"]:
        raise ValueError("merge refused")
    Path("STOP").write_text(result["sha"] + "\n")
    actual = api("git/commits/" + result["sha"])
    if actual["tree"]["sha"] != tree or [p["sha"] for p in actual["parents"]] != [base]:
        raise ValueError("unexpected merge tree or parent, paused")
    Path("STOP").unlink()
    print(f"Merged #{n} {actual['sha']} tree={tree}")


if __name__ == "__main__":
    main()

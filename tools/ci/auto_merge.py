"""Owner-side GitHub coordinator. Never check out PRs or execute their code."""
import datetime as dt
import hashlib
import io
import json
from pathlib import Path
import re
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
GATE = "合入验证"
WORKFLOWS = {"Goodnotebility iOS": "ios", "Web, server and shared resources": "checks",
             "开发文档与源码入口": "guides", "更新日志": "changelog", "原生评审缓存盘点": "mac-storage"}
LEGACY_QUIET = 300  # The single-pass mode has no separate gate to recheck.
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
            ...on StatusContext{id context state description creator{login} createdAt targetUrl}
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


def own_gate(pr):
    commit = pr["commits"]["nodes"][-1]["commit"]
    rollup = commit.get("statusCheckRollup") or {}
    return next((c for c in rollup.get("contexts", {}).get("nodes", []) if c.get("context") == GATE), None)


def green(pr, *, preparing=False):
    """Return the last activity time and evidence for a complete, green head."""
    reviews = pr["latestOpinionatedReviews"]
    if (pr["isDraft"] or pr["baseRefName"] != "main" or (pr["author"] or {}).get("login") != OWNER
            or pr["headRepository"] != dict(databaseId=REPO_ID, nameWithOwner=REPO)
            or pr["mergeable"] != "MERGEABLE"
            or pr["mergeStateStatus"] not in (("CLEAN", "BLOCKED") if preparing else ("CLEAN",))
            or pr["reviewDecision"] not in (None, "APPROVED") or reviews["pageInfo"]["hasNextPage"]
            or any(r["state"] == "CHANGES_REQUESTED" for r in reviews["nodes"])):
        return None
    commit = pr["commits"]["nodes"][-1]["commit"]
    rollup = commit["statusCheckRollup"]
    if (commit["oid"] != pr["headRefOid"] or not rollup
            or (rollup["state"] != "SUCCESS" and not (
                preparing and rollup["state"] == "PENDING" and (own_gate(pr) or {}).get("state") == "PENDING"))
            or rollup["contexts"]["pageInfo"]["hasNextPage"]):
        return None
    times = [pr["updatedAt"]] + [r["updatedAt"] for r in reviews["nodes"]]
    statuses, runs = {}, {}
    for c in rollup["contexts"]["nodes"]:
        if c.get("context") == GATE:
            # Publishing the gate must not change its own evidence.
            if ((c["creator"] or {}).get("login") != OWNER or
                    c["state"] not in (("SUCCESS", "PENDING") if preparing else ("SUCCESS",))):
                return None
            continue
        if "context" in c:
            if c["state"] != "SUCCESS":
                return None
            times.append(c["createdAt"])
            if c["context"] in (DESCRIPTION, BATCH):
                if (c["creator"] or {}).get("login") != "github-actions":
                    return None
                statuses[c["context"]] = c["targetUrl"]
            continue
        if "checkSuite" not in c or c.get("name") == GATE:
            return None
        suite = c["checkSuite"]
        if (c["status"] != "COMPLETED" or c["conclusion"] not in ("SUCCESS", "SKIPPED")
                or suite["status"] != "COMPLETED" or suite["conclusion"] != "SUCCESS"
                or not c["completedAt"]):
            return None
        times.append(c["completedAt"])
        run = suite["workflowRun"]
        # A label can start a supplementary diagnosis on the same head.
        # It must finish, but never supplies a formal plan or simulator result.
        if run and run["workflow"]["name"] == "iPad focused diagnostics":
            continue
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


def plan_step(run_id, head, label):
    """Require affirmative checkout evidence in the same plan, never infer it from a skip."""
    jobs = api(f"actions/runs/{run_id}/jobs?filter=latest&per_page=100")
    plans = [job for job in jobs["jobs"] if job["name"] == "plan"]
    if len(plans) != 1 or jobs["total_count"] != len(jobs["jobs"]):
        return False
    plan = plans[0]
    return (plan["head_sha"] == head and plan["run_id"] == run_id and plan["conclusion"] == "success"
            and any(step["name"] == label and step["conclusion"] == "success"
                    for step in plan["steps"]))


def simulator_only(run_id, head):
    return plan_step(run_id, head, "确认独立选测无需重复设备构建")


def triggers_plan(path):
    # Mirror ios.yml. AGENTS.md inside synchronized targets is intentionally included.
    if path.startswith("ios/"):
        return not re.fullmatch(r"ios/(?:(?:ci/)?[^/]+|NoteOCR/.+)\.md", path)
    return path in {"shared/tutor-prompts.json", ".github/workflows/ios.yml", "tools/ci/pr_scope.py",
                    "tools/ci/mac-cache.sh", "tools/ci/mac_host_preflight.py"}


def only_test_target_guides(paths):
    # checks.yml excludes both test directories. Their verified guides still need plan and guides.
    return (any(pr_scope.TARGET_GUIDE.fullmatch(p) for p in paths)
            and all(re.fullmatch(r"ios/MilesWrite(?:UI)?Tests/AGENTS\.md", p)
                    or p.startswith(("docs/", ".agents/", "changes/"))
                    or re.fullmatch(r"(?:ios/|ios/ci/)?[^/]+\.md", p) for p in paths))


def coverage(diff, ticket, runs, pr):
    """Require the scheduled work itself, including path-specific jobs absent from a rollup."""
    if not diff:
        return False
    paths = {p for _, p in diff}
    jobs = {name: {job for job, state in checks.items() if state == "SUCCESS"}
            for name, (_, checks) in runs.items()}
    ios = jobs.get("Goodnotebility iOS", set())
    web = jobs.get("Web, server and shared resources", set())
    native = any(map(triggers_plan, paths))
    if (native or ios or ticket) and "plan" not in ios:
        return False
    candidate = pr_scope.non_simulator_scope(diff)
    lanes, proof = candidate or (pr_scope.scope(diff), False)
    if proof:
        if not plan_step(runs["Goodnotebility iOS"][0], pr["headRefOid"], "确认工程排除项或回执查询无需模拟器"):
            # A failed exclusion check asks Actions for full validation.
            lanes = pr_scope.ALL
        if only_test_target_guides(paths):
            if "guides" not in jobs.get("开发文档与源码入口", set()):
                return False
            lanes = lanes & pr_scope.NATIVE
    if not (ios | web | jobs.get("开发文档与源码入口", set()) | jobs.get("更新日志", set())):
        return False
    notes = {"CHANGELOG.md", "ios/CHANGELOG.md", "ios/MilesWrite/JournalReleases.json",
             "tools/ci/changelog.py", ".github/workflows/changelog.yml"}
    if (paths & notes or any(p.startswith("changes/") for p in paths)) and "notes" not in jobs.get("更新日志", set()):
        return False
    if not (ios or web) and any(p.endswith(".md") for p in paths) and "guides" not in jobs.get("开发文档与源码入口", set()):
        return False
    if lanes & pr_scope.WEB_CHECKS and "verify" not in web:
        return False
    if (lanes & (pr_scope.WEB_CHECKS | {"ci"}) or web) and "static" not in web:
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


def need_guides(diff):
    return any(p.endswith(".md") or (p.startswith("ios/MilesWrite") and "/" in p[4:])
               or p in {"tools/ci/test_module_docs.py", ".github/workflows/guides.yml"} for _, p in diff)


def verified_runs(pr, runs, base=None):
    for workflow, (rid, checks) in runs.items():
        run = api(f"actions/runs/{rid}")
        if workflow not in WORKFLOWS or run.get("path") != f".github/workflows/{WORKFLOWS[workflow]}.yml":
            return False
        if (not trusted(run) or run["id"] != rid or run["event"] != "pull_request" or run["head_sha"] != pr["headRefOid"]
                or not any(p["number"] == pr["number"] and p["base"]["ref"] == "main"
                           and (base is None or p["base"].get("sha") == base)
                           and p["head"]["sha"] == pr["headRefOid"] for p in run["pull_requests"])):
            return False
        attempt = run["run_attempt"]
        if type(attempt) is not int or attempt < 1:
            return False
        result = api(f"actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100")
        jobs = result["jobs"]
        if (not jobs or result["total_count"] != len(jobs) or len(jobs) != len(checks)
                or len({j["name"] for j in jobs}) != len(jobs)
                or any(j["run_id"] != rid or j["run_attempt"] != attempt or j["head_sha"] != pr["headRefOid"]
                       or j["status"] != "completed" or j["conclusion"] not in ("success", "skipped")
                       or checks.get(j["name"]) != j["conclusion"].upper() for j in jobs)):
            return False
        print(f"#{pr['number']} {workflow} run={rid} attempt={attempt} passed=" +
              ",".join(sorted(name for name, outcome in checks.items() if outcome == "SUCCESS")), flush=True)
    return bool(runs)


def verify_candidate(number, base, row, data):
    _, ticket, runs = data
    diff = files(number)
    if need_guides(diff) and runs.get("开发文档与源码入口", (None, {}))[1].get("guides") != "SUCCESS":
        return False
    if any(path in (".github/workflows/mac-storage.yml", "tools/ci/mac_storage.py") for _, path in diff):
        storage = runs.get("原生评审缓存盘点", (None, {}))[1]
        if storage not in ({"storage (0)": "SUCCESS"}, {"storage (1)": "SUCCESS", "storage (2)": "SUCCESS"}):
            return False
    return coverage(diff, ticket, runs, row) and verified_runs(row, runs, None if ticket else base)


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
        return dict(json.loads(archive.read("queue.json")), inspection=rid)


def choose(queue, base, rows, ready, now, *, preparing=False):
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
        if (n not in ready or n != step["pr"] or n != order[i] or not (
                    step["action"] == "confirm_authorization" or
                    (preparing and step["action"] == "review" and rows[n]["mergeStateStatus"] == "BLOCKED"
                     and rows[n]["reviewDecision"] in (None, "APPROVED")))
                or ready[n][1] != RUNS + str(batch["run"]) or step["head"] != rows[n]["headRefOid"]
                or step["tree"] != batch["expected_tree"] or step["tree"] != batch["trees"][i]
                or step["preview_source"] not in ("github", "github_rest", "pinned_merge_tree")
                or batch["result"]["passed"] != order):
            return None
        for number in order[i:]:
            evidence = green(rows[number], preparing=preparing) if number in rows else None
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


def digest(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


class InspectionDelay:
    """Keep only an opaque snapshot key and deadlines. Never cache a positive decision."""
    def __init__(self, path, key):
        self.path, self.key, self.count, self.until = path, key, 0, 0
        try:
            record = json.loads(path.read_text())
            if record["key"] == key and 0 < record["count"] <= 4:
                self.count = int(record["count"])
                self.until = int(record["until"])
        except (OSError, ValueError, TypeError, KeyError, OverflowError):
            pass

    def waiting(self, now):
        return 0 < self.until - now <= 600

    def defer(self, reason):
        self.count = min(4, self.count + 1)
        delay = (60, 120, 300, 600)[self.count - 1]
        self.until = int(time.time()) + delay
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(dict(key=self.key, count=self.count, until=self.until)))
        tmp.replace(self.path)
        print(f"No progress ({reason}), inspect unchanged candidates again in {delay}s", flush=True)


def publish_status(pr, state, message, link):
    current = own_gate(pr)
    if current and current["state"] == state.upper() and current["description"] == message:
        return
    response = api("statuses/" + pr["headRefOid"], "-f", "context=" + GATE, "-f", "state=" + state,
                   "-f", "description=" + message, "-f", "target_url=" + link)
    if response["state"] != state or response["creator"]["login"] != OWNER:
        raise ValueError("unexpected status publisher")


def gate_message(n, base, tree, pr, evidence):
    decision = digest([n, base, tree, pr["headRefOid"], pr["title"], pr["headRefName"], pr["labels"], evidence])
    return f"#{n}  主线 {base[:12]}  源码树 {tree[:12]}  核验 {decision[:16]}"


def gate_evidence(n, queue, rows, ready):
    if not ready[n][1]:
        return ready[n]
    batch = queue["batch"]
    # Bind the entire verified remainder, not the inspection run number or
    # observation timestamp, which necessarily change on each fresh query.
    plan = {key: batch[key] for key in ("id", "base", "run", "members", "order",
                                        "integrated", "trees", "expected_tree", "result")}
    remainder = []
    for number in batch["order"][batch["integrated"]:]:
        pr = rows[number]
        contexts = pr["commits"]["nodes"][-1]["commit"]["statusCheckRollup"]["contexts"]["nodes"]
        checks = sorted((c for c in contexts if c.get("context") != GATE), key=digest)
        remainder.append([number, pr["headRefOid"], pr["title"], pr["headRefName"], pr["labels"],
                          pr["reviewDecision"], pr["latestOpinionatedReviews"], ready[number], checks])
    return [plan, remainder]


def batch_gates_to_verify(base, rows, active):
    # Defer only an existing owner gate for a still-green batch on this base
    # while this invocation obtains an independent queue proof. The printed
    # tree prefix is not a proof or a positive merge decision.
    pending = set()
    for n, evidence in active.items():
        gate = own_gate(rows[n]) or {}
        link = gate.get("targetUrl") or ""
        if (evidence[1] and gate.get("state") == "SUCCESS"
                and (gate.get("creator") or {}).get("login") == OWNER
                and link.startswith(RUNS) and link.removeprefix(RUNS).isdecimal()
                and int(link.removeprefix(RUNS)) > 0
                and re.fullmatch(rf"#{n}  主线 {base[:12]}  源码树 [0-9a-f]{{12}}  核验 [0-9a-f]{{16}}",
                                 gate.get("description") or "")):
            pending.add(n)
    return pending


def revoke_stale(base, rows, active, *, defer=(), only=None, verified_step=None, pending=None):
    retained = set()
    for n, pr in rows.items():
        if only is not None and n not in only:
            continue
        gate = own_gate(pr)
        if (not gate or gate["state"] != "SUCCESS" or (gate.get("creator") or {}).get("login") != OWNER
                or (pr.get("author") or {}).get("login") != OWNER
                or pr.get("headRepository") != dict(databaseId=REPO_ID, nameWithOwner=REPO)):
            continue
        if n in defer:
            continue
        evidence = active.get(n)
        if evidence:
            if evidence[1]:
                # The queue may reconstruct the exact tested prefix when
                # GitHub's potential merge commit is missing or outdated.
                # Only the freshly verified next step may retain its gate.
                if (verified_step and verified_step[0] == n
                        and gate["description"] == gate_message(n, base, verified_step[1], pr, verified_step[2])):
                    retained.add(n)
                    continue
            else:
                preview = pr["potentialMergeCommit"]
                if (preview and preview["parents"]["totalCount"] == 2
                        and [p["oid"] for p in preview["parents"]["nodes"]] == [base, pr["headRefOid"]]
                        and gate["description"] == gate_message(n, base, preview["tree"]["oid"], pr, evidence)):
                    continue
        # If a status write fails, don't automatically replay that uncertain
        # write from the outer cleanup block. The next service invocation
        # must re-read GitHub before any further attempt.
        if pending is not None:
            pending.discard(n)
        publish_status(pr, "pending", "主线、检查或合入条件变化，等待重新核验", f"https://github.com/{REPO}/pull/{n}")
    return retained


def main(*, publish=False, observe=False, state=None):
    if Path("STOP").exists():
        raise ValueError("paused for merge verification")
    base, rows = snapshot()
    active = {n: data for n, p in rows.items() if (data := green(p, preparing=publish))}
    print(f"main={base[:12]} open={len(rows)} green={sorted(active)}", flush=True)
    deferred = batch_gates_to_verify(base, rows, active) if publish and not observe else set()
    try:
        if publish and not observe:
            revoke_stale(base, rows, active, defer=deferred)
        coordinate(base, rows, active, deferred, publish=publish, observe=observe, state=state)
    finally:
        # Do not leave a batch's previously successful gate in place if
        # fresh inspection, verification or the final read failed.
        if deferred:
            revoke_stale(base, rows, active, only=deferred)


def coordinate(base, rows, active, deferred, *, publish, observe, state):
    # In gated mode the first pass can only publish. A new queue inspection
    # and matching evidence in a subsequent pass are required to merge.
    quiet = 0 if publish or observe else LEGACY_QUIET
    possible = {n: data for n, data in active.items() if time.time() - data[0] >= max(0, quiet - 55)}
    if not possible or not (publish or observe or enabled()):
        return
    # Include all open tickets, reviews and merge previews. Changes wake the next timer tick.
    delay = InspectionDelay(state, digest([base, rows, sorted(possible)])) if state else None
    if delay and delay.waiting(time.time()) and not deferred:
        return
    try:
        queue = inspect_queue(base)
    except Exception:
        if delay:
            delay.defer("inspection unavailable")
        raise
    batch = queue["batch"]
    print("Queue", batch["state"], batch.get("next_pr"), flush=True)
    while selected := choose(queue, base, rows, possible, time.time(), preparing=publish):
        n, tree = selected
        _, ticket, _ = possible[n]
        required = batch["order"][batch["integrated"]:] if ticket else [n]
        if all(k in possible and verify_candidate(k, base, rows[k], possible[k]) for k in required):
            last = max(possible[k][0] for k in required)
            break
        print(f"#{n} missing required checks, current base or provenance")
        # Only independent candidates may advance past one with incomplete evidence.
        del possible[n]
    else:
        if delay:
            delay.defer(batch.get("reason") or batch["state"])
        return
    if observe:
        print(f"Would validate #{n} on {base} tree={tree}", flush=True)
        return
    if quiet:
        time.sleep(max(0, last + quiet + 1 - time.time()))
    if not publish and not enabled():
        return
    # End slow API lookups before the final read of reviews, checks and main.
    if publish and not all(verified_runs(rows[k], possible[k][2], None if ticket else base) for k in required):
        return
    proof = gate_evidence(n, queue, rows, possible) if publish else None
    if deferred:
        # Settle other gates before the last read, not between it and the
        # protected merge. Keep the selected exact proof provisional until
        # the final snapshot has confirmed it again.
        step = (n, tree, proof)
        retained = revoke_stale(base, rows, possible, only=deferred, verified_step=step, pending=deferred)
        deferred.intersection_update(retained)
    current, fresh = snapshot()
    now = time.time()
    ready = {k: data for k, data in possible.items() if k in fresh and now - data[0] >= quiet
             and all(fresh[k][key] == rows[k][key]
                     for key in ("headRefOid", "title", "headRefName", "labels"))
             and green(fresh[k], preparing=publish) == data}
    if (current != base or any(k not in ready for k in required)
            or choose(queue, current, fresh, ready, now, preparing=publish) != selected):
        return
    head = fresh[n]["headRefOid"]
    if publish:
        fresh_proof = gate_evidence(n, queue, fresh, ready)
        if fresh_proof != proof:
            return
        message = gate_message(n, base, tree, fresh[n], fresh_proof)
        status = own_gate(fresh[n]) or {}
        if status.get("state") != "SUCCESS" or status.get("description") != message:
            publish_status(fresh[n], "success", message, RUNS + str(queue["inspection"]))
            deferred.clear()
            print(f"Validated #{n} on {base} tree={tree}, recheck before merge", flush=True)
            return
        # The published status must predate this dispatch and survive its final read.
        if own_gate(rows[n]) != status:
            return
        prior = status.get("targetUrl") or ""
        previous = prior.removeprefix(RUNS)
        if (not prior.startswith(RUNS) or not previous.isdecimal()
                or int(previous) in (0, queue["inspection"])):
            raise ValueError("expected a new inspection after the published gate")
        # Never use a BLOCKED preview or a pending self-status to merge.
        merge_enabled = enabled()
        if choose(queue, current, fresh, ready, time.time(), preparing=True) != selected:
            return
        if (not merge_enabled or green(fresh[n]) != ready[n]
                or (queue["next"] and queue["next"]["action"] != "confirm_authorization")):
            # A freshly verified gate can await GitHub's CLEAN transition;
            # neither a disabled service nor this wait authorizes merging.
            deferred.clear()
            if delay:
                delay.defer("merge not enabled or not clean")
            return
    if delay:
        state.unlink(missing_ok=True)
    print(f"Squash #{n} {head} after {int(now-last)}s", flush=True)
    result = api(f"pulls/{n}/merge", "-X", "PUT", "-f", "sha=" + head, "-f", "merge_method=squash")
    if not result["merged"]:
        raise ValueError("merge refused")
    Path("STOP").write_text(result["sha"] + "\n")
    actual = api("git/commits/" + result["sha"])
    if actual["tree"]["sha"] != tree or [p["sha"] for p in actual["parents"]] != [base]:
        raise ValueError("unexpected merge tree or parent, paused")
    Path("STOP").unlink()
    deferred.clear()
    print(f"Merged #{n} {actual['sha']} tree={tree}")


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--publish-gate", action="store_true")
    parser.add_argument("--observe", action="store_true")
    args = parser.parse_args()
    print(f"Coordinator revision directory={Path(__file__).resolve().parents[2].name}", flush=True)
    main(publish=args.publish_gate, observe=args.observe, state=None if args.observe else Path("inspection.json"))

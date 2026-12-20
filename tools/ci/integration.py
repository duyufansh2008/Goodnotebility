"""Serialized main coordinator. The only persistent writes are artifacts and PR statuses."""
import datetime as dt
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import zipfile

import auto_batch
import batch_queue as queue
from batch_rules import NOTES, policy, urgent
from batch_queue import REPO, RUNS, BaselineChanged, summary
from merge_batch import need, oid

PLAN = "ios-order-v1"
RESULT = "ios-verdict-v1"
WORKFLOW = ".github/workflows/ios-auto-batch.yml"
OWNER = REPO.split("/")[0]


def read(path, *, binary=False):
    raw = subprocess.check_output(["gh", "api", "repos/" + REPO + "/" + path], timeout=30)
    return raw if binary else json.loads(raw)


def output(key, value):
    with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
        print(key + "=" + json.dumps(value, separators=(",", ":")), file=stream)


def save(name, value):
    (Path(os.environ["RUNNER_TEMP"]) / name).write_text(json.dumps(value, indent=2) + "\n")


def ticket(row):
    status = row["commits"]["nodes"][-1]["commit"]["status"] or {}
    return status.get("ticket") or {}


def short_wait(selected, rows, now, window):
    """A recent compatible PR still in planning can justify ONE bounded wait."""
    if len(selected) != 1 or selected[0]["solo"]:
        return 0
    first = selected[0]
    remaining = min(window, window - (now - first["time"]))
    if remaining <= 0:
        return 0
    for row in rows.values():
        if (row["isDraft"] or row["headRefOid"] == first["head"] or row["mergeable"] == "CONFLICTING"
                or row["reviewDecision"] == "CHANGES_REQUESTED" or row["files"]["pageInfo"]["hasNextPage"]
                or (row["headRepository"] or {}).get("nameWithOwner") != REPO
                or (row["author"] or {}).get("login") != OWNER or row["labels"]["pageInfo"]["hasNextPage"]
                or urgent(row["title"], row["headRefName"], [v["name"] for v in row["labels"]["nodes"]])
                or ticket(row).get("state") not in (None, "PENDING")):
            continue
        age = now - dt.datetime.fromisoformat(row["updatedAt"].replace("Z", "+00:00")).timestamp()
        paths = {v["path"] for v in row["files"]["nodes"]}
        if 0 <= age <= window and policy(paths) == "batch" and (paths - NOTES).isdisjoint(first["paths"]):
            return remaining
    return 0


def load_artifact(item, name):
    need(item["name"] == name and not item["expired"] and 0 < item["size_in_bytes"] < 65536,
         "wrong or expired queue artifact")
    raw = read(f"actions/artifacts/{int(item['id'])}/zip", binary=True)
    need(len(raw) < 65536, "oversized artifact")
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        info, = archive.infolist()
        need(info.filename == name + ".json" and info.file_size < 65536, "unexpected queue record")
        return json.loads(archive.read(info))


def trusted(run):
    return (run["path"] == WORKFLOW and run["head_branch"] == "main"
            and run["event"] in {"workflow_run", "schedule", "workflow_dispatch"}
            and all(run[k]["login"] == OWNER for k in ("actor", "triggering_actor"))
            and all(run[k]["full_name"] == REPO and run[k]["private"] is True
                    for k in ("repository", "head_repository")))


def previous():
    # Filter by the producer and the exact attempt. A successful select, or an
    # artifact from a PR, can never stand in for a successful native job.
    for item in read(f"actions/artifacts?name={PLAN}&per_page=10")["artifacts"]:
        if item["expired"]:
            continue
        rid = int(item["workflow_run"]["id"])
        run = read(f"actions/runs/{rid}")
        if not trusted(run):
            continue
        order = load_artifact(item, PLAN)
        if (order["schema"], order["run"], order["attempt"], order["base"]) != (
                1, rid, run["run_attempt"], run["head_sha"]):
            return None
        jobs = read(f"actions/runs/{rid}/attempts/{order['attempt']}/jobs?per_page=100")["jobs"]
        native = [j for j in jobs if j["name"] == "native"]
        if not native or native[0]["status"] != "completed":
            if run["status"] == "completed":
                return order, None, "invalidated"
            return order, None, "testing" if native and native[0]["status"] == "in_progress" else "selected"
        job, = native
        if job["conclusion"] != "success":
            return order, None, "failed" if job["conclusion"] == "failure" else "invalidated"
        passed = {s["name"] for s in job["steps"] if s["conclusion"] == "success"}
        if not {"验证临时组合，按需定位失败", "保存调度结果"} <= passed:
            return order, None, "invalidated"
        need(job["run_id"] == rid and job.get("run_attempt", order["attempt"]) == order["attempt"]
             and job["head_sha"] == order["base"], "native identity changed")
        artifact, = read(f"actions/runs/{rid}/artifacts?name={RESULT}")["artifacts"]
        verdict = load_artifact(artifact, RESULT)
        current = read(f"actions/runs/{rid}")
        need(trusted(current) and current["run_attempt"] == order["attempt"]
             and current["head_sha"] == order["base"], "attempt changed")
        return order, verdict, "verified" if verdict["passed"] else "failed"
    return None


def group(order, verdict):
    members = order["members"]
    if verdict is None:
        return members, order["trees"]
    passed = verdict["passed"]
    kept = [m for m in members if m["pr"] in passed]
    need(verdict["id"] == order["id"] and [m["pr"] for m in kept] == passed, "unbound result")
    trees = [oid(t) for t in verdict["trees"]]
    need(len(trees) == len(kept) and verdict["tree"] == (trees[-1] if kept else None)
         and (kept != members or trees == order["trees"]), "wrong tested tree or order")
    return kept, trees


def landed(base, original, members, trees, get=read):
    """Verify every first parent, actual tree and merged PR association, including squash."""
    if base == original:
        return 0
    tip = oid(base)
    commits = []
    for _ in members:
        commit = get("git/commits/" + tip)
        if commit["sha"] != tip or not commit["parents"]:
            return None
        commits.append((tip, oid(commit["tree"]["sha"])))
        tip = oid(commit["parents"][0]["sha"])
        if tip == original:
            break
    if tip != original:
        return None
    for (sha, tree), member, expected in zip(reversed(commits), members, trees):
        pr = get(f"pulls/{member['pr']}")
        if (tree != expected or not pr["merged_at"] or pr["merge_commit_sha"] != sha
                or pr["number"] != member["pr"] or pr["head"]["sha"] != member["head"]
                or pr["base"]["ref"] != "main" or any(
                    pr[k]["repo"]["full_name"] != REPO for k in ("head", "base"))):
            return None
    return len(commits)


def evaluate(base, rows, prior, get=read):
    if not prior:
        return dict(state="waiting", reason="no_plan")
    order, verdict, state = prior
    members, trees = group(order, verdict)
    record = dict(state=state, id=order["id"], run=order["run"], base=order["base"],
                  members=order["members"], trees=trees, result=verdict, order=[m["pr"] for m in members])
    if not members or state in ("invalidated", "failed"):
        return dict(record, reason="no_verified_group")
    count = landed(base, order["base"], members, trees, get)
    if count is None:
        return dict(record, state="invalidated", reason="baseline_changed")
    if count == len(members):
        return dict(record, state="completed", integrated=count)
    published = True
    for member in members[count:]:
        n = member["pr"]
        row = rows.get(n)
        if not row or row["headRefOid"] != member["head"] or row["isDraft"]:
            return dict(record, state="invalidated", reason="withdrawn_or_updated")
        status = ticket(row)
        done = status.get("state") == "SUCCESS" and status.get("targetUrl") == RUNS + str(order["run"])
        if not done and status.get("id") != member["ticket"]:
            return dict(record, state="invalidated", reason="ticket_replaced")
        published &= done
        if row["mergeable"] == "UNKNOWN" or not row["potentialMergeCommit"] and row["mergeable"] != "CONFLICTING":
            return dict(record, state="waiting", reason="preview_pending")
        item = queue.entry(row, base, published=RUNS + str(order["run"]))
        if (not item or item["solo"] != member["solo"] or item["paths"] != member["paths"]
                or (not count and item["tree"] != member["tree"])):
            return dict(record, state="invalidated", reason="scope_review_or_conflict")
    following = members[count]["pr"]
    if queue.entry(rows[following], base, published=RUNS + str(order["run"]))["tree"] != trees[count]:
        return dict(record, state="invalidated", reason="unexpected_prefix_tree")
    if state == "verified" and published:
        record.update(state="integrating" if count else "awaiting_merge", next_pr=following,
                      expected_tree=trees[count])
    return dict(record, integrated=count)


def publish(base, rows, order, verdict):
    """Idempotent even if a prior publish died between two status writes."""
    members, trees = group(order, verdict)
    numbers = [m["pr"] for m in members]
    run = order["run"]
    writes = []
    for member in order["members"]:
        n = member["pr"]
        row = rows.get(n)
        if not row or row["headRefOid"] != member["head"]:
            return False
        ok = n in numbers
        status = ticket(row)
        state = "success" if ok else "failure"
        if status.get("targetUrl") == RUNS + str(run) and status.get("state") == state.upper():
            if not ok or queue.entry(row, base, published=RUNS + str(run)):
                continue
        if queue.entry(row, base) != member:
            return False
        message = (f"离线回归与设备验证通过 {numbers} · main {base[:9]} · 树 {trees[-1][:9]}"
                   if ok else "批次验证失败，请查阅分组记录后修正")
        writes.append((member["head"], state, message, run))
    if writes:
        if read("git/ref/heads/main")["object"]["sha"] != base:
            raise BaselineChanged("回写前主线已推进")
        for args in writes:
            queue.post(*args)
    return True


def report(base, rows, record, selected=()):
    waiting = [dict(pr=n, head=r["headRefOid"], ticket=ticket(r).get("state"),
                    review=r["reviewDecision"], merge=r["mergeStateStatus"], draft=r["isDraft"])
               for n, r in sorted(rows.items())]
    data = dict(schema=1, repository=REPO, main=base, batch=record, open=waiting,
                ready=[m["pr"] for m in selected], merge_authorized=False)
    summary(f"主线 {base}，队列 {record['state']}，原因 {record.get('reason', '—')}，"
            f"合入顺序 {record.get('order', [])}，下一个待审 {record.get('next_pr', '—')}，就绪 {data['ready']}。")
    save("queue.json", data)
    output("snapshot", True)


def select(base, inspect=False):
    rows = queue.snapshot(base)
    prior = previous()
    record = evaluate(base, rows, prior)
    if not inspect and prior:
        order, verdict, phase = prior
        if record["state"] == "invalidated":
            summary("批次失效，重新规划仍在队列中的提交：" + record["reason"])
            for m in order["members"]:
                row = rows.get(m["pr"])
                if (row and row["headRefOid"] == m["head"] and ticket(row).get("state") == "SUCCESS"
                        and ticket(row).get("targetUrl") == RUNS + str(order["run"])
                        and (ticket(row).get("creator") or {}).get("login") == "github-actions"):
                    queue.post(m["head"], "pending", f"等待拼批 #{m['pr']}", os.environ["GITHUB_RUN_ID"])
            rows = queue.snapshot(base)
        elif verdict is not None and base == order["base"] and record["state"] in ("verified", "failed"):
            if publish(base, rows, order, verdict):
                rows = queue.snapshot(base)
                record = evaluate(base, rows, prior)
                summary("核对已有原生结果，已回写的状态不重复发送。")
    selected = queue.choose(queue.ready(base, rows).values())
    if inspect or record["state"] in ("testing", "selected", "verified", "integrating", "awaiting_merge") or (
            record.get("reason") == "preview_pending"):
        report(base, rows, record, selected)
        return
    # A bounded handoff lets the coordinator land CI updates between batches.
    # Never block an urgent ticket or rely on an operator clearing a flag.
    hold = int(os.environ.get("HOLD_UNTIL") or 0) - time.time()
    if selected and not selected[0]["solo"] and 0 < hold <= 1800:
        report(base, rows, dict(record, reason="scheduled_handoff"), selected)
        return
    window = min(90, max(0, int(os.environ.get("BATCH_WINDOW") or 75)))
    delay = short_wait(selected, rows, time.time(), window)
    until = time.monotonic() + delay
    while delay > 0:
        time.sleep(min(delay, 10))
        rows = queue.snapshot(base)
        selected = queue.choose(queue.ready(base, rows).values())
        delay = min(until - time.monotonic(), short_wait(selected, rows, time.time(), window))
    if not selected:
        report(base, rows, record)
        return
    auto_batch.prepare(base, selected)
    numbers = [m["pr"] for m in selected]
    plan = auto_batch.candidate(base, selected, numbers, materialize=False)
    rid, attempt = int(os.environ["GITHUB_RUN_ID"]), int(os.environ["GITHUB_RUN_ATTEMPT"])
    order = dict(schema=1, run=rid, attempt=attempt, base=base, members=selected, order=numbers,
                 trees=plan["prefix_trees"], digest=plan["plan_sha256"],
                 id=f"{rid}.{attempt}.{plan['plan_sha256']}", scope="offline-full+device")
    save(PLAN + ".json", order)
    output("batch", selected)
    output("plan", order)
    report(base, rows, dict(order, state="selected"), selected)


def main():
    env = os.environ
    need(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_REF"] == "refs/heads/main", "main only")
    base = oid(env["GITHUB_SHA"])
    try:
        if sys.argv[1] == "select":
            select(base, env.get("INSPECT") == "true")
        elif sys.argv[1] == "publish":
            order = json.loads(env["ORDER"])
            need(order["base"] == base and order["run"] == int(env["GITHUB_RUN_ID"])
                 and order["attempt"] == int(env["GITHUB_RUN_ATTEMPT"]), "wrong publish attempt")
            rows = queue.snapshot(base)
            if env["JOB"] == "success" and not env["RESULT"]:
                summary("调度快照已变化，未执行原生测试，等待重新规划。")
                return
            verdict = json.loads(env["RESULT"]) if env["JOB"] == "success" else dict(
                id=order["id"], passed=[], tree=None, trees=[])
            if not publish(base, rows, order, verdict):
                summary("队列成员或审阅状态已变化，不回写旧结果。")
                return
            summary(f"批次 {order['id']}，实际通过 {verdict['passed']}，源码树 {verdict['tree']}。")
            need(len(verdict["passed"]) == len(order["members"]), "batch failed or partially passed")
        else:
            raise ValueError("unknown operation")
    except BaselineChanged as error:
        summary(f"调度基线变化（baseline_changed），{error}。本轮不提供合并证明。")


if __name__ == "__main__":
    main()

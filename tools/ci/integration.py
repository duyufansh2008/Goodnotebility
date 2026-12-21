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
from pr_scope import NATIVE_NOTE
from batch_queue import REPO, RUNS, BaselineChanged, summary
from merge_batch import MergeConflict, hydrate_batch_blobs, need, oid

PLAN = "ios-order-v1"
RESULT = "ios-verdict-v1"
WORKFLOW = ".github/workflows/ios-auto-batch.yml"
OWNER = REPO.split("/")[0]


def read(path, *, binary=False):
    raw = queue.read_api(["repos/" + REPO + "/" + path], timeout=30)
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
                or not queue.local_repository(row["headRepository"])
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
            and all((run.get(k) or {}).get("login") == OWNER for k in ("actor", "triggering_actor"))
            and all(repo.get("full_name") == REPO and repo.get("id") == queue.REPO_ID
                    for repo in (run.get("repository") or {}, run.get("head_repository") or {})))


def previous(parent=None):
    # Filter by the producer and the exact attempt. A successful select, or an
    # artifact from a PR, can never stand in for a successful native job.
    endpoint = f"actions/runs/{int(parent)}/artifacts?name={PLAN}" if parent else f"actions/artifacts?name={PLAN}&per_page=10"
    for item in read(endpoint)["artifacts"]:
        if item["expired"]:
            continue
        rid = int(parent or item["workflow_run"]["id"])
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
        artifacts = read(f"actions/runs/{rid}/artifacts?name={RESULT}")["artifacts"]
        if len(artifacts) != 1 or artifacts[0]["expired"]:
            return order, None, "invalidated"
        artifact, = artifacts
        verdict = load_artifact(artifact, RESULT)
        if order.get("parent") and "Upload exact full auto-batch receipt" not in passed:
            return order, None, "invalidated"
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
    if order.get("parent"):
        record["parent"] = order["parent"]
    if order.get("deferred"):
        record["deferred"] = order["deferred"]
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
        item = queue.entry(row, base, published=RUNS + str(order["run"]), rebuild=True)
        if (not item or item["solo"] != member["solo"] or item["paths"] != member["paths"]
                or (not count and item["tree"] is not None and item["tree"] != member["tree"])):
            return dict(record, state="invalidated", reason="scope_review_or_conflict")
    following = members[count]["pr"]
    preview = queue.entry(rows[following], base, published=RUNS + str(order["run"]), rebuild=True)
    if preview["tree"] is not None and preview["tree"] != trees[count]:
        return dict(record, state="invalidated", reason="unexpected_prefix_tree")
    if state == "verified" and published:
        if preview["tree"] is None:
            return dict(record, state="waiting", integrated=count, reason="preview_pending")
        return resolved(record, count, following, trees[count], "github", preview["merge"])
    return dict(record, integrated=count)


def request_preview(number):
    # GET only. Updating a business branch to trigger a preview changes the proof.
    return json.loads(subprocess.check_output(
        ["gh", "api", "-H", "Cache-Control: no-cache", f"repos/{REPO}/pulls/{number}"], timeout=8))


def refresh_front(base, rows, prior, record):
    """Only the next prefix is comparable with today's main. Never expose a stale merge ID."""
    if record.get("reason") != "preview_pending":
        return rows, record
    count = record["integrated"]
    n = record["order"][count]
    head = rows[n]["headRefOid"]
    expected = record["trees"][count]
    for delay in (0, 2):
        try:
            if delay:
                time.sleep(delay)
            pr = request_preview(n)
            rows = queue.snapshot(base)
            record = evaluate(base, rows, prior)
        except (OSError, subprocess.SubprocessError):
            continue
        if record.get("reason") != "preview_pending":
            return rows, record
        if (pr["number"] != n or pr["state"] != "open" or pr["draft"] or pr["head"]["sha"] != head
                or pr["base"]["ref"] != "main" or any(pr[k]["repo"]["full_name"] != REPO for k in ("base", "head"))):
            return rows, dict(record, reason="preview_identity_changed")
        if pr["mergeable"] is False:
            return rows, dict(record, reason="preview_conflict")
        if pr["mergeable"] is not True or rows[n]["mergeable"] != "MERGEABLE":
            continue
        if pr["base"]["sha"] == base and pr.get("merge_commit_sha"):
            sha = oid(pr["merge_commit_sha"])
            commit = read("git/commits/" + sha)
            if commit["sha"] == sha and [p["sha"] for p in commit["parents"]] == [base, head]:
                if commit["tree"]["sha"] != expected:
                    return rows, dict(record, state="invalidated", reason="unexpected_prefix_tree")
                return rows, resolved(record, count, n, expected, "github_rest", sha)
        if not delay:
            continue
        # Reconstruct this exact step in the isolated bare repository, without
        # a checkout, a PR workflow, or the legacy additive notes driver.
        member = dict(pr=n, head=head, tree=expected, merge=None)
        try:
            auto_batch.fetch_members([member])
            hydrate_batch_blobs(REPO, base, [head], ".")
            plan = auto_batch.candidate(base, [member], [n], materialize=False)
            need(plan["prefix_trees"] == [expected], "wrong reconstructed prefix")
        except MergeConflict as error:
            return rows, dict(record, state="invalidated", reason=error.reason)
        except ValueError:
            return rows, dict(record, state="invalidated", reason="prefix_not_verified")
        except (OSError, subprocess.SubprocessError):
            break
        rows = queue.snapshot(base)
        record = evaluate(base, rows, prior)
        if record.get("reason") != "preview_pending":
            return rows, record
        if rows[n]["mergeable"] == "MERGEABLE":
            return rows, resolved(record, count, n, expected, "pinned_merge_tree", None)
    return rows, dict(record, reason="preview_timeout")


def resolved(record, count, n, tree, source, preview):
    result = dict(record, integrated=count, state="integrating" if count else "awaiting_merge",
                  next_pr=n, expected_tree=tree, preview_source=source, preview=preview)
    result.pop("reason", None)
    return result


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
            if not ok or queue.entry(row, base, published=RUNS + str(run), rebuild=True):
                continue
        if not queue.matches(row, base, member):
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


def resource_runs(status):
    page = 1
    while True:
        data = read(f"actions/runs?status={status}&per_page=100&page={page}")
        yield from data["workflow_runs"]
        if data["total_count"] <= 100 * page:
            return
        need(data["workflow_runs"], "incomplete workflow list")
        page += 1


def resources():
    """Observe assignments and waiting jobs without requiring runner-admin permissions."""
    jobs, observed = [], set()
    # A split listener pending on its concurrency group can make the whole
    # run pending while its primary simulator is already running XCTest.
    for status in ("pending", "waiting", "queued", "in_progress"):
        for run in resource_runs(status):
            if (run["id"] in observed or not run["path"].startswith(".github/workflows/ios")
                    or (run["head_repository"] or {}).get("full_name") != REPO):
                continue
            observed.add(run["id"])
            batch = read(f"actions/runs/{int(run['id'])}/attempts/{int(run['run_attempt'])}/jobs?per_page=100")
            need(batch["total_count"] == len(batch["jobs"]), "incomplete job list")
            for job in batch["jobs"]:
                labels = sorted(set(job.get("labels", [])) & {"miles-ci", "miles-simulator", "miles-sim-1", "miles-sim-2"})
                if labels and job["status"] in {"queued", "waiting", "in_progress", "pending"}:
                    # The API can return created_at again as started_at,
                    # even for a job still waiting with runner_id = 0.
                    running = job["status"] == "in_progress"
                    step = next((s for s in job.get("steps", []) if s["status"] == "in_progress"), {})
                    jobs.append(dict(run=run["id"], attempt=run["run_attempt"], job=job["id"], task=job["name"],
                                     labels=labels, runner_id=job.get("runner_id") or None, status=job["status"],
                                     queued_at=job["created_at"], started_at=job["started_at"] if running else None,
                                     step=step.get("number") if running else None,
                                     step_started_at=step.get("started_at") if running else None))
    return jobs


def resource_summary(jobs, now):
    """Report requested labels, not presumed machine availability or queue order."""
    def age(value):
        try:
            parsed = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
            if parsed.tzinfo is not None:
                return max(0, now - int(parsed.timestamp()))
        except (AttributeError, TypeError, ValueError, OverflowError):
            pass
        return None

    def link(job):
        run, number = int(job["run"]), int(job["job"])
        return f"[{number}]({RUNS}{run}/job/{number})"

    result = {}
    for labels in sorted({tuple(j["labels"]) for j in jobs}):
        matching = [j for j in jobs if tuple(j["labels"]) == labels]
        active = [j for j in matching if j["status"] == "in_progress"]
        waiting = [j for j in matching if j["status"] != "in_progress"]
        dated = [(seconds, j["job"], j) for j in waiting if (seconds := age(j["queued_at"])) is not None]
        seconds, job, oldest = max(dated, default=(None, None, None))
        label = " + ".join(labels)
        result[label] = dict(running=len(active), waiting=len(waiting), longest_wait_seconds=seconds,
                             longest_wait_job=job)
        line = f"- `{label}` 执行中 {len(active)} 项，等待 {len(waiting)} 项。"
        if oldest:
            line += f"已知等待最久的作业 {link(oldest)} 已等 {seconds} 秒。"
        for item in active:
            line += f" 执行中 {link(item)}"
            if type(item["step"]) is int:
                line += f" 位于步骤 {item['step']}"
                if (elapsed := age(item["step_started_at"])) is not None:
                    line += f"，该步骤已运行 {elapsed} 秒"
            line += "。"
        summary(line)
    if not result:
        summary("本次查询未发现执行中或等待的原生作业。")
    elif result.get("miles-sim-2", {}).get("waiting", 0) > 1:
        summary("多项作业限定二号。若一号有空档，新建的独立全量 PR 可按说明选择「【共享模拟器】」。"
                "已有作业保留排队，不要为此重新推送。")
    return result


def next_step(record, rows):
    n = record.get("next_pr")
    if n is None:
        return None
    row = rows[n]
    return dict(pr=n, head=row["headRefOid"], tree=record["expected_tree"],
                preview=record["preview"], preview_source=record["preview_source"], review=row["reviewDecision"],
                action="review" if row["mergeStateStatus"] != "CLEAN" or row["reviewDecision"] not in (
                    "APPROVED", None) else "confirm_authorization")


def extend(record, selected, rows, base):
    """One extra group at most. Only cumulative product-only trees qualify for offline_gate."""
    if (os.environ.get("LOOKAHEAD") != "true" or record["state"] != "awaiting_merge"
            or record["base"] != base or not selected or selected[0]["solo"] or record.get("parent")
            or len(record["order"]) != len(record["members"]) or len(record["order"]) >= 4):
        return []
    prefix = [queue.entry(rows[n], base, published=RUNS + str(record["run"])) for n in record["order"]]
    if any(not m or m["solo"] or rows[m["pr"]]["mergeStateStatus"] != "CLEAN"
           or rows[m["pr"]]["reviewDecision"] not in (None, "APPROVED") for m in prefix):
        return []
    group = []
    for m in prefix + selected:
        if (any(not path.startswith("ios/MilesWrite/") and not NATIVE_NOTE.fullmatch(path) for path in m["paths"])
                or any(m["head"] == old["head"] or set(m["paths"]).intersection(old["paths"]) for old in group)):
            if m in prefix:
                return []
            continue
        group.append(m)
        if len(group) == 4:
            break
    return group if len(group) > len(prefix) else []



def legacy(base, rows, exclude):
    """Only migrate a current ticket from an older, trusted workflow on a different base."""
    changed = False
    for n, row in rows.items():
        t = ticket(row)
        url = t.get("targetUrl") or ""
        if (n in exclude or t.get("state") != "SUCCESS"
                or not (t.get("description") or "").startswith("离线回归与设备验证通过 ")
                or not queue.entry(row, base, published=url, rebuild=True)):
            continue
        run = read("actions/runs/" + str(int(url.removeprefix(RUNS))))
        if trusted(run) and run["status"] == "completed" and run["head_sha"] != base:
            queue.post(row["headRefOid"], "pending", f"等待拼批 #{n}", os.environ["GITHUB_RUN_ID"])
            summary(f"#{n} 的旧回执不属于当前主线，已重新登记原提交。")
            changed = True
    return changed


def report(base, rows, record, selected=()):
    waiting = [dict(pr=n, head=r["headRefOid"], ticket=ticket(r).get("state"),
                    review=r["reviewDecision"], merge=r["mergeStateStatus"], draft=r["isDraft"],
                    preview_base=r["baseRefOid"], refresh_preview=r["baseRefOid"] != base)
               for n, r in sorted(rows.items())]
    data = dict(schema=1, repository=REPO, main=base, batch=record, open=waiting,
                ready=[m["pr"] for m in selected], merge_authorized=False)
    data["next"] = next_step(record, rows)
    data["waiting"] = [r["pr"] for r in waiting if r["ticket"] == "PENDING"
                       and r["pr"] not in record.get("order", [])]
    if os.environ.get("INSPECT") == "true":
        data["resources"] = resources()
    data["observed_at"] = int(time.time())
    if "resources" in data:
        data["by_label"] = resource_summary(data["resources"], data["observed_at"])
    summary(f"主线 {base}，队列 {record['state']}，原因 {record.get('reason', '—')}，"
            f"合入顺序 {record.get('order', [])}，下一个待审 {record.get('next_pr', '—')}，就绪 {data['ready']}。")
    save("queue.json", data)
    output("snapshot", True)


def remaining(order, rows, base):
    start = len(order["parent"]["order"])
    suffix = []
    for m in order["members"][start:]:
        row = rows.get(m["pr"])
        current = queue.entry(row, base, rebuild=True, published=RUNS + str(order["run"])) if row else None
        if (not current or current["head"] != m["head"] or current["paths"] != m["paths"] or current["solo"]
                or (current["ticket"] != m["ticket"] and ticket(row)["targetUrl"] != RUNS + str(order["run"]))):
            return None
        suffix.append(current)
    return dict(order, base=base, members=suffix, trees=order["trees"][start:])


def select(base, inspect=False):
    rows = queue.snapshot(base)
    prior = previous()
    record = evaluate(base, rows, prior)
    if prior and prior[0].get("parent"):
        order, verdict, phase = prior
        parent = order["parent"]
        predecessor = previous(parent["run"])
        # A speculative job cannot replace the front batch or hold up its merge.
        if not predecessor or predecessor[0]["id"] != parent["id"] or predecessor[2] != "verified":
            record = dict(record, state="invalidated", reason="parent_attempt_changed")
            record.pop("next_pr", None)
        elif record.get("integrated", 0) < len(parent["order"]):
            front = evaluate(base, rows, predecessor)
            rows, front = refresh_front(base, rows, predecessor, front)
            if front["state"] in ("integrating", "awaiting_merge", "waiting"):
                front["prediction"] = dict(id=order["id"], order=order["order"], state=phase)
                report(base, rows, front, queue.choose(queue.ready(base, rows).values()))
                return
            if front["state"] == "invalidated":
                prior, record = predecessor, front
        elif phase == "verified" and record["state"] == "verified" and not inspect:
            # Absorb only a complete prefix. Independently recompose the remaining
            # previews on real main, including the exact intermediate trees.
            suffix = remaining(order, rows, base)
            if suffix:
                remaining_members = suffix["members"]
                auto_batch.prepare(base, remaining_members)
                combined = auto_batch.candidate(base, remaining_members,
                    [m["pr"] for m in remaining_members], materialize=False)
                if combined["prefix_trees"] == suffix["trees"]:
                    result = dict(verdict, trees=suffix["trees"], passed=[m["pr"] for m in remaining_members])
                    if publish(base, rows, suffix, result):
                        rows = queue.snapshot(base)
                        record = evaluate(base, rows, prior)
                else:
                    record = dict(record, state="invalidated", reason="prediction_tree_changed")
            else:
                record = dict(record, state="invalidated", reason="suffix_changed")
    rows, record = refresh_front(base, rows, prior, record)
    if not inspect:
        # The explicit invalidation loop owns these tickets in plan order.
        protected = {m["pr"] for m in record.get("members", [])}
        if legacy(base, rows, protected):
            rows = queue.snapshot(base)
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
                rows, record = refresh_front(base, rows, prior, record)
                summary("核对已有原生结果，已回写的状态不重复发送。")
    selected = queue.choose(queue.ready(base, rows).values())
    prediction = extend(record, selected, rows, base) if not inspect else []
    if inspect or (not prediction and record["state"] in (
            "testing", "selected", "verified", "integrating", "awaiting_merge")) or (
            record["state"] == "waiting" and record.get("id")):
        report(base, rows, record, selected)
        return
    # A bounded handoff lets the coordinator land CI updates between batches.
    # Never block an urgent ticket or rely on an operator clearing a flag.
    hold = int(os.environ.get("HOLD_UNTIL") or 0) - time.time()
    if selected and not selected[0]["solo"] and 0 < hold <= 1800:
        report(base, rows, dict(record, reason="scheduled_handoff"), selected)
        return
    parent = None
    if prediction:
        parent = dict(id=record["id"], run=record["run"], order=record["order"], url=RUNS + str(record["run"]))
        selected = prediction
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
    deferred = []
    while selected:
        try:
            auto_batch.prepare(base, selected, parent)
            numbers = [m["pr"] for m in selected]
            plan = auto_batch.candidate(base, selected, numbers, materialize=False)
            break
        except MergeConflict as error:
            # Never remove a proven predecessor from a speculative combination.
            deferred.append(dict(pr=error.pr, reason=error.reason))
            summary(f"#{error.pr} 不能按顺序合入（{error.reason}），保留登记票，不启动该组合的原生测试。")
            selected = [m for m in selected if m["pr"] != error.pr]
            if parent and (error.pr in parent["order"] or len(selected) <= len(parent["order"])):
                report(base, rows, dict(record, deferred=deferred))
                return
    else:
        report(base, rows, dict(state="waiting", reason="merge_conflict", deferred=deferred))
        return
    rid, attempt = int(os.environ["GITHUB_RUN_ID"]), int(os.environ["GITHUB_RUN_ATTEMPT"])
    order = dict(schema=1, run=rid, attempt=attempt, base=base, members=selected, order=numbers,
                 trees=plan["prefix_trees"], digest=plan["plan_sha256"],
                 id=f"{rid}.{attempt}.{plan['plan_sha256']}", scope="offline-full+device")
    if parent:
        need(order["trees"][:len(parent["order"])] == record["trees"], "prediction changed the prefix")
        order["parent"] = parent
    if deferred:
        order["deferred"] = deferred
    save(PLAN + ".json", order)
    output("batch", selected)
    output("plan", order)
    report(base, rows, dict(order, state="selected"), selected)


def replay():
    """Read-only rehearsal. Nothing from a branch may enter the queue or prove a merge."""
    base = oid(subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip())
    rows, prior = queue.snapshot(base), previous()
    record = evaluate(base, rows, prior)
    rows, record = refresh_front(base, rows, prior, record)
    summary(f"只读预演，主线 {base}，状态 {record['state']}，原因 {record.get('reason', '—')}，"
            f"队首 {record.get('next_pr', '—')}，来源 {record.get('preview_source', '—')}，"
            f"预期树 {record.get('expected_tree', '—')}。不提供合并凭据。")
    if record["state"] != "awaiting_merge":
        return
    members, expected = group(*prior[:2])
    auto_batch.fetch_members(members)
    hydrate_batch_blobs(REPO, base, [m["head"] for m in members], ".")
    try:
        plan = auto_batch.candidate(base, members, record["order"], materialize=False)
        need(plan["prefix_trees"] == expected, "different prefix trees")
        summary(f"运行 {record['run']} 的逐步合并树一致。")
    except MergeConflict as error:
        summary(f"运行 {record['run']} 的计划无法按序合入，#{error.pr} 发生 {error.reason}。需重新规划。")


def main():
    env = os.environ
    if sys.argv[1:] == ["replay"]:
        need(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_EVENT_NAME"] == "workflow_dispatch"
             and env["GITHUB_REF"].startswith("refs/heads/ci/"), "CI replay only")
        replay()
        return
    need(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_REF"] == "refs/heads/main", "main only")
    base = oid(env["GITHUB_SHA"])
    try:
        if sys.argv[1] == "select":
            select(base, env.get("INSPECT") == "true")
        elif sys.argv[1] == "publish":
            order = json.loads(env["ORDER"])
            need(order["base"] == base and order["run"] == int(env["GITHUB_RUN_ID"])
                 and order["attempt"] == int(env["GITHUB_RUN_ATTEMPT"]), "wrong publish attempt")
            if order.get("parent"):
                summary("预测组合只留存独立回执，前序全部按计划合入后才核对并回写新增成员。")
                need(env["JOB"] == "success" and (not env["RESULT"] or
                     json.loads(env["RESULT"])["passed"] == order["order"]), "prediction failed")
                return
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

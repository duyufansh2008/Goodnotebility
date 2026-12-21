"""One owner-requested sweep of pinned old heads. No branch updates or merge authority."""
import json
import os
import re
import subprocess
import sys

import auto_batch
from batch_queue import REPO, RUNS, local_repository, summary
from batch_rules import NOTES, urgent, policy
from merge_batch import compose, need, oid


CONTEXT = "iOS 积压回归"
QUERY = """
query {
  repository(owner:"duyufansh2008", name:"Goodnotebility") {
    databaseId nameWithOwner ref(qualifiedName:"refs/heads/main"){target{oid}}
    pullRequests(first:100, states:OPEN, baseRefName:"main") {
      pageInfo { hasNextPage }
      nodes {
        number isDraft author{login} headRepository{databaseId nameWithOwner} headRefOid headRefName
        title reviewDecision labels(first:30){nodes{name} pageInfo{hasNextPage}}
        files(first:13){nodes{path changeType} pageInfo{hasNextPage}}
        commits(last:1){nodes{commit{oid
          status{
            text:context(name:"简体中文说明检查"){state creator{login}}
            auto:context(name:"iOS 批量回归"){state}
            prior:context(name:"iOS 积压回归"){state description}
          }
          statusCheckRollup{contexts(first:70){pageInfo{hasNextPage}
            nodes{...on CheckRun{name status conclusion}}
          }}
        }}}
      }
    }
  }
}
"""


def pins(text):
    entries = text.split(",")
    need(1 <= len(entries) <= 32 and all(re.fullmatch(r"[1-9][0-9]*@[0-9a-f]{40}", e) for e in entries),
         "expected 1–32 PR@SHA entries")
    result = {int(n): head for n, head in (e.split("@") for e in entries)}
    need(len(result) == len(entries) == len(set(result.values())), "repeated request or head")
    return result


def eligible(pr, head, base):
    need(pr and not pr["isDraft"] and pr["headRefOid"] == head, "关闭、草稿或提交已变化")
    need(local_repository(pr["headRepository"])
         and (pr["author"] or {}).get("login") == REPO.split("/")[0], "非所有者同仓提交")
    need(pr["reviewDecision"] != "CHANGES_REQUESTED", "等待审阅修改")
    commit = pr["commits"]["nodes"][-1]["commit"]
    status = commit["status"] or {}
    text = status.get("text") or {}
    need(commit["oid"] == head and text.get("state") == "SUCCESS"
         and (text["creator"] or {}).get("login") == "github-actions", "说明检查未通过")
    prior = status.get("prior")
    need(not status.get("auto") and not (prior and base[:12] in (prior["description"] or "")),
         "已进入新队列或已补跑")
    need(commit.get("statusCheckRollup"), "缺少检查记录")
    checks = commit["statusCheckRollup"]["contexts"]
    need(not checks["pageInfo"]["hasNextPage"], "检查记录过多，无法确定范围")
    sims = [j for j in checks["nodes"] if j.get("name") == "simulator"]
    need(sims and all(j["status"] == "COMPLETED" and j["conclusion"] in
                      {"FAILURE", "CANCELLED", "TIMED_OUT", "STARTUP_FAILURE"} for j in sims),
         "模拟器已通过、正在排队或缺少旧失败记录")
    need(not any(j.get("name") in {"plan", "build", "enqueue"} and j["status"] != "COMPLETED"
                 for j in checks["nodes"]), "其他原生任务仍在运行")
    files = pr["files"]
    paths = sorted({f["path"] for f in files["nodes"]} - NOTES)
    mode = policy(paths)
    need(not files["pageInfo"]["hasNextPage"] and mode in ("batch", "full")
         and all(f["changeType"] in ("ADDED", "MODIFIED") for f in files["nodes"])
         and any(p.endswith(".swift") for p in paths), "范围涉及脚本、删除或未登记文件")
    solo = mode == "full" or pr["labels"]["pageInfo"]["hasNextPage"] or urgent(
        pr["title"], pr["headRefName"], [label["name"] for label in pr["labels"]["nodes"]])
    return dict(pr=pr["number"], head=oid(head), paths=paths, solo=solo)


def live(base):
    data = json.loads(subprocess.check_output(["gh", "api", "graphql", "-f", "query=" + QUERY], timeout=60))
    need(not data.get("errors"), "incomplete GitHub snapshot")
    repo = data["data"]["repository"]
    need(local_repository(repo), "unexpected repository")
    need(repo["ref"]["target"]["oid"] == base, "main changed, discard stale results")
    need(not repo["pullRequests"]["pageInfo"]["hasNextPage"], "too many open requests")
    return {pr["number"]: pr for pr in repo["pullRequests"]["nodes"]}


def matches(base, prs, members):
    try:
        return all(eligible(prs.get(m["pr"]), m["head"], base) == m for m in members)
    except ValueError:
        return False


def group(items):
    # Place the most contended files first, so isolated edits can fill spare spaces.
    batches = []
    shared = [m for m in items if not m["solo"]]
    def conflicts(m):
        return sum(bool(set(m["paths"]).intersection(other["paths"])) for other in shared)
    for item in sorted(shared, key=lambda m: (-conflicts(m), m["pr"])):
        for batch in batches:
            if len(batch) < 4 and all(set(item["paths"]).isdisjoint(m["paths"]) for m in batch):
                batch.append(item)
                break
        else:
            batches.append([item])
    return sorted(batches, key=len, reverse=True) + [[m] for m in items if m["solo"]]


def build(base, members, materialize=False, checkout="."):
    need(len(members) == 1 or not any(m["solo"] for m in members), "independent check required")
    def snapshot(repo, numbers):
        return base, members
    return compose(REPO, [m["pr"] for m in members], checkout, snapshot, materialize=materialize,
                   automatic=True, backlog=True)


def plan(base, requested):
    prs = live(base)
    items = []
    for n, head in requested.items():
        try:
            items.append(eligible(prs.get(n), head, base))
        except ValueError as exc:
            summary(f"跳过 #{n}，{exc}")
    if not items:
        return
    subprocess.run(["git", "fetch", "--no-tags", "--no-recurse-submodules", "--no-write-fetch-head",
                    "origin", *[f"refs/pull/{m['pr']}/head" for m in items]], check=True, timeout=150)
    accepted = []
    for m in items:
        try:
            build(base, [m])
            accepted.append(m)
        except ValueError as exc:
            summary(f"跳过 #{m['pr']}，{exc}")
    batches = []
    for members in group(accepted):
        result = build(base, members)
        name = "积压 " + "-".join(str(m["pr"]) for m in members)
        tree = result["combined_tree"]
        batches.append(dict(name=name, members=members, tree=tree))
        summary(f"{name}，主线 {base}，临时树 {tree}，成员 " +
                "、".join(f"#{m['pr']} {m['head']}" for m in members))
    if batches:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("groups=" + json.dumps(batches, ensure_ascii=False, separators=(",", ":")), file=out)


def prepare(base, batch):
    members = batch["members"]
    need(matches(base, live(base), members), "head, review or checks changed before execution")
    auto_batch.fetch_members(members)


def run(base, batch):
    def pinned():
        result = build(base, batch["members"], materialize=True)
        need(result["combined_tree"] == oid(batch["tree"]), "candidate differs from planned tree")
        return result
    auto_batch.run(base, batch["members"], backlog=pinned)


def publish(base, batches, run_id, attempt):
    path = f"repos/{REPO}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100"
    jobs = json.loads(subprocess.check_output(["gh", "api", path], timeout=45))["jobs"]
    prs = live(base)
    for batch in batches:
        members, name = batch["members"], batch["name"]
        found = [j for j in jobs if j["name"] == name and j["head_sha"] == base]
        if len(found) != 1 or not matches(base, prs, members):
            summary(f"{name} 输入变化或缺少本次作业，未写入状态")
            continue
        job, = found
        step = next((s for s in job["steps"] if s["name"] == "验证本批完整离线用例与设备构建"), None)
        if not step or step["conclusion"] not in ("success", "failure"):
            summary(f"{name} 未执行完整测试步骤，保留原状态")
            continue
        ok = job["conclusion"] == step["conclusion"] == "success"
        link = RUNS + f"{run_id}/job/{job['id']}"
        description = f"{name} {'通过' if ok else '未通过'} · main {base[:12]} · 树 {batch['tree'][:12]} · 仅供诊断"
        summary(f"[{description}]({link})")
        for m in members:
            subprocess.run(["gh", "api", f"repos/{REPO}/statuses/{m['head']}", "--silent",
                            "-f", f"context={CONTEXT}", "-f", "state=" + ("success" if ok else "failure"),
                            "-f", "description=" + description, "-f", "target_url=" + link], check=True, timeout=30)


if __name__ == "__main__":
    env = os.environ
    need(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_REF"] == "refs/heads/main"
         and env["GITHUB_EVENT_NAME"] == "workflow_dispatch" and env["GITHUB_RUN_ATTEMPT"] == "1",
         "owner dispatch on main only")
    base = oid(env["GITHUB_SHA"])
    if sys.argv[1] == "plan":
        plan(base, pins(env["PINNED"]))
    elif sys.argv[1] == "publish":
        publish(base, json.loads(env["GROUPS_JSON"]), int(env["GITHUB_RUN_ID"]), int(env["GITHUB_RUN_ATTEMPT"]))
    else:
        {"prepare": prepare, "run": run}[sys.argv[1]](base, json.loads(env["BATCH"]))

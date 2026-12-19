"""The pending status on each exact head is the queue. No Mac-local shared state."""
import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from batch_rules import NOTES, policy, urgent
from merge_batch import need, oid


REPO = "duyufansh2008/Goodnotebility"
RUNS = f"https://github.com/{REPO}/actions/runs/"
CONTEXT = "iOS 批量回归"
QUERY = """
query ($cursor: String) {
  repository(owner:"duyufansh2008",name:"Goodnotebility") {
    isPrivate ref(qualifiedName:"refs/heads/main"){target{oid}}
    pullRequests(states:OPEN,baseRefName:"main",first:50,after:$cursor) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number title headRefName isDraft baseRefOid headRefOid author {login}
        headRepository { nameWithOwner } reviewDecision mergeable
        labels(first:50) {nodes{name} pageInfo{hasNextPage}}
        files(first:13) {nodes{path} pageInfo{hasNextPage}}
        potentialMergeCommit {oid tree{oid} parents(first:2){totalCount nodes{oid}}}
        commits(last:1) {nodes{commit{oid status{
          ticket:context(name:"iOS 批量回归"){id state description createdAt targetUrl creator{login}}
          text:context(name:"简体中文说明检查"){state creator{login}}
        }}}}
      }
    }
  }
}
"""


def entry(pr, base):
    n, head = pr["number"], pr["headRefOid"]
    if (pr["isDraft"] or pr["baseRefOid"] != base or pr["reviewDecision"] == "CHANGES_REQUESTED"
            or (pr["headRepository"] or {}).get("nameWithOwner") != REPO
            or (pr["author"] or {}).get("login") != REPO.split("/")[0]):
        return None
    commit = pr["commits"]["nodes"][-1]["commit"]
    status = commit["status"] or {}
    ticket, text = status.get("ticket"), status.get("text")
    if (commit["oid"] != head or not ticket or ticket["state"] != "PENDING"
            or ticket["description"] != f"等待拼批 #{n}"
            or not re.fullmatch(re.escape(RUNS) + "[1-9][0-9]*", ticket["targetUrl"] or "")
            or not text or text["state"] != "SUCCESS"
            or any((s["creator"] or {}).get("login") != "github-actions" for s in (ticket, text))):
        return None
    merge = pr["potentialMergeCommit"]
    if (pr["mergeable"] != "MERGEABLE" or not merge or merge["parents"]["totalCount"] != 2
            or [p["oid"] for p in merge["parents"]["nodes"]] != [base, head]):
        print(f"#{n} 等待当前主线的无冲突合并快照")
        return None
    files = {item["path"] for item in pr["files"]["nodes"]}
    if pr["files"]["pageInfo"]["hasNextPage"] or policy(files) != "batch":
        print(f"#{n} 范围变化，需更新分支重新规划")
        return None
    labels = [item["name"] for item in pr["labels"]["nodes"]]
    return dict(pr=n, head=oid(head), ticket=ticket["id"],
                time=int(dt.datetime.fromisoformat(ticket["createdAt"].replace("Z", "+00:00")).timestamp()),
                solo=pr["labels"]["pageInfo"]["hasNextPage"] or urgent(pr["title"], pr["headRefName"], labels),
                paths=sorted(files - NOTES), tree=oid(merge["tree"]["oid"]), merge=oid(merge["oid"]))


def pending(base):
    cursor, queue = None, {}
    while True:
        args = ["gh", "api", "graphql", "-f", "query=" + QUERY]
        if cursor:
            args += ["-f", "cursor=" + cursor]
        data = json.loads(subprocess.check_output(args, timeout=40))
        need(not data.get("errors"), "incomplete PR snapshot")
        repo = data["data"]["repository"]
        need(repo["isPrivate"] and repo["ref"]["target"]["oid"] == base, "main moved")
        page = repo["pullRequests"]
        for pr in page["nodes"]:
            item = entry(pr, base)
            if item:
                queue[item["pr"]] = item
        if not page["pageInfo"]["hasNextPage"]:
            return queue
        cursor = page["pageInfo"]["endCursor"]


def choose(items, now):
    ordered = sorted(items, key=lambda m: (not m["solo"], m["time"], m["pr"]))
    for i, first in enumerate(ordered):
        group = [first]
        if first["solo"]:
            return group
        used = set(first["paths"])
        for other in ordered[i+1:]:
            if not used.intersection(other["paths"]) and other["head"] not in {m["head"] for m in group}:
                group.append(other)
                used.update(other["paths"])
                if len(group) == 4:
                    break
        age = now - first["time"]
        if len(group) == 4 or (len(group) >= 2 and age >= 300) or age >= 600:
            return group
    return []


def summary(line):
    print(line)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        print(line, file=out)


def select(base):
    queue = pending(base)
    selected = choose(queue.values(), time.time())
    summary(f"主线 {base}，可排队 {sorted(queue)}，本批 {[m['pr'] for m in selected]}。"
            "仅登记过当前提交的 PR 参与。无到期批次时不分配 Xcode。")
    if selected:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("batch=" + json.dumps(selected, separators=(",", ":")), file=out)


def publish(base, selected, result):
    current = pending(base)
    if not all(current.get(m["pr"]) == m for m in selected):
        summary("队列、审批状态或合并快照发生变化。废弃本次结果，下一轮重新选择。")
        return
    passed = result.get("passed", [])
    need(isinstance(passed, list) and set(passed) <= {m["pr"] for m in selected}, "wrong result")
    if passed:
        tree = oid(result["tree"])
        summary(f"通过的精确组合为 {passed}，源码树 {tree}。分开验证的部分不能合并计算。")
    for m in selected:
        ok = m["pr"] in passed
        message = (f"离线回归与设备验证通过 {passed} · main {base[:9]} · 树 {tree[:9]}"
                   if ok else "批次验证失败或无法确认，请查阅分组记录后修正")
        subprocess.run(["gh", "api", f"repos/{REPO}/statuses/{m['head']}", "--silent",
                        "-f", f"context={CONTEXT}", "-f", "state=" + ("success" if ok else "failure"),
                        "-f", "description=" + message, "-f", "target_url=" + RUNS + os.environ["GITHUB_RUN_ID"]],
                       check=True, timeout=30)


if __name__ == "__main__":
    env = os.environ
    need(env["GITHUB_REF"] == "refs/heads/main" and env["GITHUB_REPOSITORY"] == REPO, "main only")
    sha = oid(env["GITHUB_SHA"])
    if sys.argv[1] == "select":
        select(sha)
    elif sys.argv[1] == "publish":
        report = json.loads(env["RESULT"] or "{}") if env["JOB"] == "success" else {}
        publish(sha, json.loads(env["BATCH"]), report)
        need(len(report.get("passed", [])) == len(json.loads(env["BATCH"])), "batch failed or partially passed")
    else:
        sys.exit("unknown operation")

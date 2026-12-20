"""The pending status on each exact head is the queue. No Mac-local shared state."""
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time

from batch_rules import NOTES, policy, urgent
from merge_batch import need, oid


REPO = "duyufansh2008/Goodnotebility"
REPO_ID = 1491332487
RUNS = f"https://github.com/{REPO}/actions/runs/"
CONTEXT = "iOS 批量回归"
QUERY = """
query ($cursor: String) {
  repository(owner:"duyufansh2008",name:"Goodnotebility") {
    databaseId nameWithOwner ref(qualifiedName:"refs/heads/main"){target{oid}}
    pullRequests(states:OPEN,baseRefName:"main",first:50,after:$cursor) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number title headRefName updatedAt isDraft baseRef {target{oid}} baseRefOid headRefOid author {login}
        headRepository { databaseId nameWithOwner } reviewDecision mergeable mergeStateStatus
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


def local_repository(repo):
    return isinstance(repo, dict) and repo.get("databaseId") == REPO_ID and repo.get("nameWithOwner") == REPO


def entry(pr, base, *, published=None, rebuild=False):
    n, head = pr["number"], pr["headRefOid"]
    stale = pr["baseRefOid"] != base
    live = ((pr.get("baseRef") or {}).get("target") or {}).get("oid")
    if live not in (None, base) or (stale and (not rebuild or live != base)):
        return None
    if (pr["isDraft"] or pr["reviewDecision"] == "CHANGES_REQUESTED"
            or not local_repository(pr["headRepository"])
            or (pr["author"] or {}).get("login") != REPO.split("/")[0]):
        return None
    commit = pr["commits"]["nodes"][-1]["commit"]
    status = commit["status"] or {}
    ticket, text = status.get("ticket"), status.get("text")
    if (commit["oid"] != head or not ticket
            or not ((ticket["state"] == "PENDING" and ticket["description"] == f"等待拼批 #{n}")
                    or (published and ticket["state"] == "SUCCESS" and ticket["targetUrl"] == published))
            or not re.fullmatch(re.escape(RUNS) + "[1-9][0-9]*", ticket["targetUrl"] or "")
            or not text or text["state"] != "SUCCESS"
            or any((s["creator"] or {}).get("login") != "github-actions" for s in (ticket, text))):
        return None
    merge = pr["potentialMergeCommit"]
    current = (not stale and pr["mergeable"] == "MERGEABLE" and merge
               and merge["parents"]["totalCount"] == 2
               and [p["oid"] for p in merge["parents"]["nodes"]] == [base, head])
    # An absent or lagging preview is never evidence. A separately identified
    # live base lets the trusted coordinator recompute the tree from Git objects.
    if not current and not (rebuild and live == base and pr["mergeable"] in ("MERGEABLE", "UNKNOWN")):
        print(f"#{n} 等待当前主线的无冲突合并快照", file=sys.stderr)
        return None
    files = {item["path"] for item in pr["files"]["nodes"]}
    if pr["files"]["pageInfo"]["hasNextPage"] or policy(files) != "batch":
        print(f"#{n} 范围变化，需更新分支重新规划", file=sys.stderr)
        return None
    labels = [item["name"] for item in pr["labels"]["nodes"]]
    return dict(pr=n, head=oid(head), ticket=ticket["id"],
                time=int(dt.datetime.fromisoformat(ticket["createdAt"].replace("Z", "+00:00")).timestamp()),
                solo=pr["labels"]["pageInfo"]["hasNextPage"] or urgent(pr["title"], pr["headRefName"], labels),
                paths=sorted(files - NOTES), tree=oid(merge["tree"]["oid"]) if current else None,
                merge=oid(merge["oid"]) if current else None)


class BaselineChanged(Exception):
    pass


def read_api(args, timeout):
    """Retry transient transport errors on queue reads only. Never replay a status write."""
    for retry in range(3):
        try:
            return subprocess.check_output(["gh", "api", *args], timeout=timeout, stderr=subprocess.PIPE)
        except subprocess.TimeoutExpired:
            if retry == 2:
                raise
        except subprocess.CalledProcessError as error:
            if retry == 2 or not re.search(
                    rb"TLS handshake timeout|i/o timeout|connection reset by peer|HTTP 50[234]\b",
                    error.stderr or b"", re.I):
                raise
        print(f"读取队列时连接中断，准备重试 {retry + 1}/2。", file=sys.stderr)
        time.sleep(retry + 1)


def snapshot(base):
    cursor, rows = None, {}
    while True:
        args = ["graphql", "-f", "query=" + QUERY]
        if cursor:
            args += ["-f", "cursor=" + cursor]
        data = json.loads(read_api(args, timeout=40))
        need(not data.get("errors"), "incomplete PR snapshot")
        repo = data["data"]["repository"]
        need(local_repository(repo), "unexpected repository")
        if repo["ref"]["target"]["oid"] != base:
            raise BaselineChanged("主线已推进，等待新基线调度")
        page = repo["pullRequests"]
        for pr in page["nodes"]:
            rows[pr["number"]] = pr
        if not page["pageInfo"]["hasNextPage"]:
            return rows
        cursor = page["pageInfo"]["endCursor"]


def ready(base, rows):
    return {n: item for n, pr in rows.items() if (item := entry(pr, base, rebuild=True))}


def matches(row, base, member, *, published=None):
    current = entry(row, base, rebuild=True, published=published)
    if not current or not all(current[k] == member[k] for k in ("head", "pr", "ticket", "paths", "solo")):
        return False
    # If GitHub refreshed a stale preview mid-flight, the new tree must agree.
    # Native composition independently recomputes the tree from the pinned IDs.
    return current["tree"] == member["tree"] or (current["tree"] is None and member["merge"] is None)


def choose(items):
    """Dispatch the oldest ready ticket and fill spare slots from this snapshot."""
    ordered = sorted(items, key=lambda m: (not m["solo"], m["time"], m["pr"]))
    if not ordered or ordered[0]["solo"]:
        return ordered[:1]
    group, used, heads = [], set(), set()
    for item in ordered:
        if item["head"] in heads or not used.isdisjoint(item["paths"]):
            continue
        group.append(item)
        used.update(item["paths"])
        heads.add(item["head"])
        if len(group) == 4:
            break
    return group


def summary(line):
    print(line)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        print(line, file=out)


def post(head, state, message, run):
    subprocess.run(["gh", "api", f"repos/{REPO}/statuses/{oid(head)}", "--silent",
                    "-f", f"context={CONTEXT}", "-f", "state=" + state,
                    "-f", "description=" + message, "-f", "target_url=" + RUNS + str(run)],
                   check=True, timeout=30)

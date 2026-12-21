"""Read-only coordination hints for branches, GitHub work and optional task proposals."""
import argparse
from itertools import combinations
import json
from pathlib import Path
import subprocess

from sources import category, commit, diff, github, inventory, module, read_tree


def connection(kind, fields):
    cursor = []
    while True:
        query = """query($owner:String!, $repo:String!, $cursor:String) {
          repository(owner:$owner, name:$repo) {
            %s(first:30, after:$cursor, states:OPEN) {
              pageInfo {hasNextPage endCursor}
              nodes {number title %s}
            }
          }
        }""" % (kind, fields)
        page = github(query, *cursor)[kind]
        yield from page["nodes"]
        if not page["pageInfo"]["hasNextPage"]:
            break
        cursor = ["-f", "cursor=" + page["pageInfo"]["endCursor"]]


def review_status(pr):
    checks = pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]
    state = checks and checks["state"]
    if pr["mergeable"] == "CONFLICTING":
        return "合并冲突"
    if state in {"FAILURE", "ERROR"}:
        return "测试或检查失败"
    if pr["isDraft"] or pr["reviewDecision"] == "CHANGES_REQUESTED":
        return "正在开发"
    if state != "SUCCESS":
        return "等待测试"
    if pr["reviewDecision"] == "APPROVED" and pr["mergeable"] == "MERGEABLE":
        return "等待合并复核"
    return "等待审查"


def open_prs(base):
    for pr in connection("pullRequests", """
        isDraft isCrossRepository headRefOid baseRefName reviewDecision mergeable
        author {login} repository {owner {login}}
        files(first:100) {totalCount nodes {path}}
        closingIssuesReferences(first:100) {nodes {number repository {nameWithOwner}}}
        commits(last:1) {nodes {commit {statusCheckRollup {state}}}}
    """):
        if pr["isCrossRepository"] or (pr["author"] or {}).get("login") != pr["repository"]["owner"]["login"]:
            continue  # never fetch, checkout or inspect external code
        head, files = pr["headRefOid"], pr["files"]
        paths = [node["path"] for node in files["nodes"]]
        info = {"head": head, "files": paths, "source": "github",
                "incomplete": len(paths) < files["totalCount"]}
        if subprocess.run(["git", "cat-file", "-e", head + "^{commit}"], stderr=subprocess.DEVNULL).returncode == 0:
            info = {**diff(base, head), "source": "git"}
        yield {**info, "id": "#" + str(pr["number"]), "title": pr["title"], "target": pr["baseRefName"],
               "status": review_status(pr), "issues": [f"{i['repository']['nameWithOwner']}#{i['number']}"
                                                       for i in pr["closingIssuesReferences"]["nodes"]]}


def issue_status(issue):
    refs = [item["source"] for item in issue["timelineItems"]["nodes"]
            if item and (item.get("source") or {}).get("repository") == issue["repository"]]
    open_prs = sorted({p["number"] for p in refs if p["state"] == "OPEN"})
    merged = sorted({p["number"] for p in refs if p["state"] == "MERGED"})
    comments = [c for c in issue["comments"]["nodes"] if c["authorAssociation"] in ("OWNER", "MEMBER", "COLLABORATOR")]
    labels = {n["name"] for n in issue["labels"]["nodes"]}
    partial = [key for key in ("timelineItems", "comments", "labels")
               if any(issue[key].get("pageInfo", {}).values())]
    if "等待真机验证" in labels or (comments and "等待真机验证" in map(str.strip, comments[-1]["body"].splitlines())):
        status = "等待真机验证"
    elif open_prs:
        status = "已有 PR"
    elif merged:
        status = "关联 PR 已合并，核对剩余验收"
    elif issue["assignees"]["totalCount"]:
        status = "已分配，确认开发进度"
    elif partial:
        status = "记录不全，先核对历史"
    else:
        status = "未见认领，先核对"
    return {"id": f"{issue['repository']['nameWithOwner']}#{issue['number']}", "partial": partial,
            "number": issue["number"], "title": issue["title"], "status": status,
            "related_open": open_prs, "related_merged": merged}


def issues():
    for issue in connection("issues", """
        repository {nameWithOwner} assignees(first:1) {totalCount} labels(first:50) {pageInfo {hasNextPage} nodes {name}}
        comments(last:10) {pageInfo {hasPreviousPage} nodes {authorAssociation body}}
        timelineItems(last:30,itemTypes:[CROSS_REFERENCED_EVENT]) {pageInfo {hasPreviousPage} nodes {
            ... on CrossReferencedEvent {source {... on PullRequest {number state repository {nameWithOwner}}}}
        }}
    """):
        yield issue_status(issue)


def link_issues(tasks, records):
    """Cross references include discussions. Keep them separate from closing links."""
    opened = {task["id"]: task for task in tasks if "target" in task and task.get("source") in ("git", "github")}
    for record in records:
        related = {}
        for number in record["related_open"]:
            task = opened.get(f"#{number}")
            if task:
                related[task["id"]] = task["status"]
                if record["id"] not in task.get("issues", ()):
                    task.setdefault("references", []).append(record["id"])
        record["related_checks"] = related


def proposal(item):
    result = {"id": item["id"], "source": "plan", "title": item.get("title", "")}
    for key in ("files", "types", "symbols", "state", "transactions", "responsibilities", "after", "issues"):
        values = item.get(key, [])
        if not isinstance(values, list) or not all(isinstance(v, str) and v for v in values):
            raise ValueError(f"{key} 应为非空字符串组成的数组")
        result[key] = values
    return result


def compare(a, b):
    common = {key: sorted(set(a.get(key, [])) & set(b.get(key, [])))
              for key in ("files", "types", "symbols", "state", "transactions", "responsibilities", "issues")}
    references = [set(t.get("issues", ())) | set(t.get("references", ())) for t in (a, b)]
    common["possible_issues"] = sorted((references[0] & references[1]) - set(common["issues"]))
    lines = []
    if a.get("base") and a["base"] == b.get("base"):
        for path in common["files"]:
            for lo, hi in a["regions"].get(path, []):
                for start, end in b["regions"].get(path, []):
                    if max(lo, start) <= min(hi, end):
                        lines.append([path, max(lo, start), min(hi, end)])
    unknown = any(not t.get("files") or t.get("incomplete") for t in (a, b))
    if lines or any(common[k] for k in ("symbols", "state", "transactions", "issues")):
        risk = "高"
    elif unknown or any(common.values()):
        risk = "中"
    else:
        risk = "低"
    return {"tasks": [a["id"], b["id"]], "risk": risk,
            "evidence": "预计范围" if "plan" in (a["source"], b["source"]) else "已提交路径",
            "common_files": {p: category(p) for p in common.pop("files")}, "common_lines": lines,
            "hints": {k: v for k, v in common.items() if v}, "incomplete": bool(unknown)}


def suggest(tasks, comparisons):
    """A deterministic greedy schedule. No worker count, reservation, assignment or execution."""
    dependencies = {t["id"]: set(t.get("after", [])) for t in tasks}
    for before, after in combinations([t for t in tasks if t["source"] == "git"], 2):
        if before["head"] == after["head"]:
            continue
        for first, second in ((before, after), (after, before)):
            if subprocess.run(["git", "merge-base", "--is-ancestor", first["head"], second["head"]]).returncode == 0:
                dependencies[second["id"]].add(first["id"])
    risky = {frozenset(p["tasks"]) for p in comparisons if p["risk"] != "低"}
    waves, done = [], set()
    while len(done) < len(tasks):
        wave = []
        for key in sorted(dependencies.keys() - done):
            if dependencies[key] <= done and all(frozenset((key, k)) not in risky for k in wave):
                wave.append(key)
        if not wave:
            break
        waves.append(wave)
        done.update(wave)
    return {"parallel_groups": waves, "merge_order": [item for wave in waves for item in wave],
            "dependencies": {k: sorted(v) for k, v in dependencies.items() if v},
            "blocked": {k: sorted(v - done) for k, v in dependencies.items() if k not in done}}


def report(tasks, index):
    ids = [t["id"] for t in tasks]
    if not all(isinstance(i, str) and i for i in ids) or len(ids) != len(set(ids)):
        raise ValueError("任务名称应为不重复的非空字符串")
    for task in tasks:
        modules = {module(path) for path in task.get("files", [])}
        task["depends_on_modules"] = sorted({e["to"] for e in index["dependencies"] if e["from"] in modules})
        task["existing"] = {k: sorted(index["implementations"][k])
                            for k in task.get("symbols", []) + task.get("types", [])
                            if k in index["implementations"]}
    pairs = [compare(a, b) for a, b in combinations(tasks, 2)]
    return {"tasks": tasks, "overlap": pairs, **suggest(tasks, pairs)}


def display(result):
    print("只读建议。路径按来源区分，符号、状态和依赖需要人工核对。")
    for t in result["tasks"]:
        print(t["id"], t.get("title", ""), t.get("status", ""), t["source"], ", ".join(t.get("files", [])))
        for name, paths in t["existing"].items():
            print("  已有实现", name, *paths)
    for pair in result["overlap"]:
        print(*pair["tasks"], pair["risk"], pair["evidence"], pair["common_files"], pair["common_lines"],
              pair["hints"], "范围不足" if pair["incomplete"] else "")
    for wave in result["parallel_groups"]:
        print("可并行开发", *wave)
    print("建议集成次序", " → ".join(result["merge_order"]))
    if result["blocked"]:
        print("缺前置任务或存在循环", result["blocked"])
    for item in result["issues"]:
        print("#" + str(item["number"]), item["title"], item["status"], "开放", item["related_open"],
              "已合入", item["related_merged"], "关联检查", item["related_checks"],
              "记录不全 " + ",".join(item["partial"]) if item["partial"] else "")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("branches", nargs="*")
    parser.add_argument("--base", default="HEAD")
    parser.add_argument("--plan", type=Path, help="JSON task array")
    parser.add_argument("--open", action="store_true", help="read owner PRs via gh")
    parser.add_argument("--issues", action="store_true", help="read open issue links via gh")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    base = commit(args.base)
    tasks = [{"id": ref, "source": "git", **diff(base, commit(ref))} for ref in args.branches]
    if args.plan:
        tasks.extend(proposal(item) for item in json.loads(args.plan.read_text(encoding="utf-8")))
    if args.open:
        tasks.extend(open_prs(base))
    records = list(issues()) if args.issues else []
    link_issues(tasks, records)
    result = report(tasks, inventory(dict(read_tree(base))))
    result.update(base=base, issues=records)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    else:
        display(result)


if __name__ == "__main__":
    main()

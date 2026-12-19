"""Coalesce identical active requests. Never import a previous verdict."""
import json
import os
import subprocess

WORKFLOW = "ios-recheck.yml"


def earlier(runs, repo, branch, sha, suite, number):
    # Only look backwards. A later request cannot cause both to stand down.
    matches = [r for r in runs if r.get("status") in {"requested", "queued", "pending", "waiting", "in_progress"}
               and r.get("event") == "workflow_dispatch" and r.get("path") == ".github/workflows/" + WORKFLOW
               and (r.get("head_repository") or {}).get("full_name") == repo
               and r.get("head_branch") == branch and r.get("head_sha") == sha
               and r.get("display_title") == "iPad recheck " + suite
               and type(r.get("id")) is int and r["id"] > 0
               and type(r.get("run_number")) is int and 0 < r["run_number"] < number]
    return min(matches, key=lambda r: r["run_number"])["id"] if matches else None


def main():
    env = os.environ
    repo, sha, suite = env["GITHUB_REPOSITORY"], env["GITHUB_SHA"], env["RECHECK_SUITE"]
    url = f"repos/{repo}/actions/workflows/{WORKFLOW}/runs?head_sha={sha}&event=workflow_dispatch&per_page=100"
    rows = json.loads(subprocess.check_output(["gh", "api", url], timeout=30))["workflow_runs"]
    other = earlier(rows, repo, env["GITHUB_REF_NAME"], sha, suite, int(env["GITHUB_RUN_NUMBER"]))
    text = (f"已有相同提交和范围的专项任务，本次未执行测试。请查看 https://github.com/{repo}/actions/runs/{other}"
            if other else f"本次专项为 {suite}，受测提交为 {sha}。")
    print(text)
    with open(env["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(text, file=summary)
    with open(env["GITHUB_OUTPUT"], "a") as out:
        print("execute=" + ("false" if other else "true"), file=out)


if __name__ == "__main__":
    main()

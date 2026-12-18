#!/usr/bin/env python3
"""One-at-a-time main integration using the exact GitHub-generated merge commit."""
import argparse
import json
import re
import subprocess
import sys


WF = "ios-merge-preview.yml"
JOB = "Combined iPad XCTest"
STEP = "Test exact combined commit"
CONFIRM = "Confirm preview still matches main and the approved PR head"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def oid(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9a-f]{40}", value), "invalid commit SHA")
    return value


def preview_ref(number, sha):
    require(re.fullmatch(r"[1-9][0-9]*", str(number)), "invalid PR number")
    return f"ci/merge-preview/pr-{number}/{oid(sha)}"


def api(repo, path, method="GET", data=None):
    args = ["gh", "api", "-X", method, f"repos/{repo}/{path}"]
    if data is not None:
        args += ["--input", "-"]
    out = subprocess.check_output(args, input=None if data is None else json.dumps(data), text=True)
    return json.loads(out)


def identity(repo, number, pr, main, merge):
    require(pr["number"] == int(number) and pr["state"] == "open" and not pr["draft"],
            "PR must be open and ready")
    require(pr["base"]["ref"] == "main" and all(
        pr[side]["repo"]["full_name"] == repo for side in ("head", "base")),
        "only same-repository PRs into main")
    base, head, sha = oid(main), oid(pr["head"]["sha"]), oid(merge["sha"])
    require(pr.get("mergeable") is True and pr.get("merge_commit_sha") == sha,
            "merge candidate absent, conflicting or being recomputed; wait and retry")
    require([p["sha"] for p in merge["parents"]] == [base, head],
            "main or PR head changed; prepare a fresh candidate")
    return sha


def current(repo, number):
    pr = api(repo, f"pulls/{number}")
    merge = api(repo, f"git/commits/{oid(pr.get('merge_commit_sha'))}")
    main = api(repo, "git/ref/heads/main")["object"]["sha"]
    return identity(repo, number, pr, main, merge)


def evidence(run, ref, sha, jobs, repo):
    require(run["event"] == "push" and run["path"] == ".github/workflows/" + WF
            and run["repository"]["full_name"] == repo and run["head_repository"]["full_name"] == repo
            and run["head_branch"] == ref and run["head_sha"] == sha and run["status"] == "completed"
            and run["conclusion"] == "success", "no successful workflow for this exact candidate")
    found = [j for j in jobs if j["name"] == JOB]
    require(len(found) == 1 and found[0]["conclusion"] == "success",
            "missing successful combined job in this run attempt")
    passed = {s["name"] for s in found[0]["steps"] if s["conclusion"] == "success"}
    require({STEP, CONFIRM} <= passed, "missing simulator test or final identity check")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("action", choices=["prepare", "verify", "proof"])
    p.add_argument("--repo", required=True)
    p.add_argument("--pr", required=True, type=int)
    p.add_argument("--sha", help="exact previously prepared SHA (required for verify/proof)")
    p.add_argument("--run", type=int, help="successful candidate workflow run (required for proof)")
    a = p.parse_args()
    require(re.fullmatch(r"[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+", a.repo) and a.pr > 0, "invalid target")
    sha = current(a.repo, a.pr)
    ref = preview_ref(a.pr, sha)
    if a.action == "prepare":
        # Unique, immutable candidate name. Never replace another person's candidate.
        api(a.repo, "git/refs", "POST", {"ref": "refs/heads/" + ref, "sha": sha})
        print(f"Prepared {ref}; wait for {WF}, then verify the exact run ID and SHA.")
        return
    require(oid(a.sha) == sha and api(a.repo, "git/ref/heads/" + ref)["object"]["sha"] == sha,
            "candidate changed; do not merge")
    if a.action == "verify":
        print(f"Verified {ref}: {sha}")
        return
    require(a.run is not None and a.run > 0, "supply successful candidate run ID")
    run = api(a.repo, f"actions/runs/{a.run}")
    jobs = api(a.repo, f"actions/runs/{a.run}/attempts/{int(run['run_attempt'])}/jobs?per_page=100")
    evidence(run, ref, sha, jobs["jobs"], a.repo)
    require(current(a.repo, a.pr) == sha, "candidate changed during validation")
    print(f"Exact test evidence verified for {sha}. No change made to main.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))

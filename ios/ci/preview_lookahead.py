#!/usr/bin/env python3
"""Inspect one next PR without creating a preview or running candidate code."""
import argparse
import json
import re
import subprocess
import sys
from urllib.parse import urlencode

from merge_candidate import JOB, WF, api, evidence, identity, oid, preview_ref, require


def snapshot(get, repo, number):
    pr = get(repo, f"pulls/{number}")
    require(pr.get("state") == "open" and pr.get("draft") is False and pr.get("mergeable") is True,
            "candidate closed, draft, conflicting or not yet computed")
    proposed = oid(pr.get("merge_commit_sha"))
    commit = get(repo, f"git/commits/{proposed}")
    base = oid(get(repo, "git/ref/heads/main")["object"]["sha"])
    sha = identity(repo, number, pr, base, commit)
    require(oid(pr["base"]["sha"]) == base, "PR base moved during lookup; retry")
    return {"schema": 1, "repository": repo, "pr": number, "base": base,
            "head": oid(pr["head"]["sha"]), "merge": sha, "tree": oid(commit["tree"]["sha"])}


def positive(value):
    return type(value) is int and value > 0


def check_run_identity(run, repo, ref, sha):
    require(run.get("repository", {}).get("full_name") == repo
            and run.get("head_repository", {}).get("full_name") == repo
            and run.get("event") == "push" and run.get("path") == ".github/workflows/" + WF
            and run.get("head_branch") == ref and run.get("head_sha") == sha
            and positive(run.get("id")) and positive(run.get("run_attempt")),
            "unexpected preview run identity")


def existing(get, candidate):
    repo, number, sha = (candidate[k] for k in ("repository", "pr", "merge"))
    ref = preview_ref(number, sha)
    query = urlencode({"event": "push", "branch": ref, "head_sha": sha, "per_page": 2})
    listing = get(repo, f"actions/workflows/{WF}/runs?{query}")
    count, rows = listing["total_count"], listing["workflow_runs"]
    require(type(count) is int and count >= 0 and isinstance(rows, list)
            and len(rows) == min(count, 2), "incomplete preview run listing")
    if not count:
        return {"state": "no-run-observed"}
    if count != 1:
        return {"state": "ambiguous-runs"}
    run = rows[0]
    check_run_identity(run, repo, ref, sha)
    run_id, attempt = run["id"], run["run_attempt"]
    result = {"run": run_id, "attempt": attempt}
    if run["status"] in {"queued", "requested", "pending", "waiting", "in_progress"}:
        return dict(result, state="already-in-flight")
    if run["status"] != "completed" or run["conclusion"] != "success":
        return dict(result, state="no-successful-preview")
    require(get(repo, "git/ref/heads/" + ref)["object"]["sha"] == sha,
            "preview ref absent or moved; do not reuse")
    jobs = get(repo, f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    rows = jobs.get("jobs")
    require(isinstance(rows, list) and type(jobs.get("total_count")) is int
            and len(rows) == jobs["total_count"], "incomplete jobs for preview attempt")
    matching = [j for j in rows if j.get("name") == JOB]
    require(len(matching) == 1, "no unique combined simulator job")
    job = matching[0]
    # This exact-attempt endpoint binds the attempt even when its job record
    # omits the optional run_attempt field. An explicitly different value fails.
    job_attempt = job.get("run_attempt", attempt)
    require(positive(job.get("run_id")) and job["run_id"] == run_id
            and positive(job_attempt) and job_attempt == attempt
            and job.get("head_sha") == sha and job.get("head_branch") == ref
            and job.get("status") == "completed", "combined job identity or status differs")
    evidence(run, ref, sha, rows, repo)
    latest = get(repo, f"actions/runs/{run_id}")
    check_run_identity(latest, repo, ref, sha)
    require(latest["id"] == run_id and latest["run_attempt"] == attempt
            and latest["status"] == "completed" and latest["conclusion"] == "success",
            "preview changed during inspection")
    # This is a pointer for the integrator, never a replacement for the last-moment proof.
    return dict(result, state="review-exact-proof")


def inspect(get, repo, number, prior=None):
    require(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo)
            and all(s not in (".", "..") for s in repo.split("/"))
            and positive(number), "invalid repository or PR")
    candidate = snapshot(get, repo, number)
    if prior is not None:
        require(type(prior) is dict and type(prior.get("candidate")) is dict
                and type(prior["candidate"].get("schema")) is int
                and positive(prior["candidate"].get("pr"))
                and prior["candidate"] == candidate, "discard stale or foreign candidate; inspect again")
    observed = existing(get, candidate)
    require(snapshot(get, repo, number) == candidate, "candidate moved during inspection; discard plan")
    return {"candidate": candidate, "preview": observed, "advisory_only": True}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("action", choices=("inspect", "recheck"))
    p.add_argument("--repo", required=True)
    p.add_argument("--pr", required=True, type=int)
    args = p.parse_args()
    prior = None
    if args.action == "recheck":
        prior = json.load(sys.stdin)
        require(isinstance(prior, dict), "expected previous plan on standard input")
    # The injected transport is GET-only; this CLI has no mechanism to mutate refs, PRs or workflows.
    def get(repo, path):
        return api(repo, path, "GET")
    print(json.dumps(inspect(get, args.repo, args.pr, prior), indent=2))


if __name__ == "__main__":
    try:
        main()
    except (AttributeError, KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))

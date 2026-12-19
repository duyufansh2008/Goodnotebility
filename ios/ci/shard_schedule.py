"""Rank complete split-pilot jobs, never choose tests or authorize their results."""
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import json
import os
import re
from statistics import median
import subprocess
import sys

import sim_products
import split_pilot
import test_shards

REPO = "duyufansh2008/Goodnotebility"
WORKFLOW = ".github/workflows/ios-split-pilot.yml"
# Short fixed digests keep the job display name readable. These are identities
# for cost hints, not security proofs. Data is trusted only via GitHub's API.
JOB = re.compile(r"iPad (\w+) \[t1:([0-9a-f]{32}):([0-9a-f]{32})\]")
LIMIT = 3


def key(value):
    return test_shards.digest(value)[:32]


def profile(identity, simulator):
    return key([1, identity["xcode"], identity["sdk"], identity["arch"], identity["config"],
                "miles-ci", simulator["runtime"], simulator["build"], simulator["type"]])


def rows_for(plan):
    # Only the canonical checkout can supply membership or change test flags.
    rows = split_pilot.matrix(plan)["include"]
    return [{"id": row["id"], "inventory": key([row["id"], plan["shards"][row["id"]]])} for row in rows]


def api(route):
    # Only fixed repository paths and GitHub-supplied validated integer IDs.
    # No logs, raw results, caches, PR data or previous executable artifacts.
    out = subprocess.check_output(["gh", "api", "--hostname", "github.com", f"repos/{REPO}/actions/{route}"],
                                  stderr=subprocess.DEVNULL, timeout=4)
    return json.loads(out)


def natural(value):
    return type(value) is int and value > 0


def trusted_run(run, current_number):
    stamp = datetime.fromisoformat(run["updated_at"].replace("Z", "+00:00"))
    return (stamp.tzinfo is not None and timedelta(0) <= datetime.now(timezone.utc) - stamp <= timedelta(days=30)
            and run.get("path") in (WORKFLOW, WORKFLOW + "@main", WORKFLOW + "@refs/heads/main")
            and run.get("event") == "workflow_dispatch"
            and run.get("status") == "completed" and run.get("conclusion") == "success"
            and run.get("head_branch") == "main"
            and all((run.get(r) or {}).get("full_name") == REPO for r in ("repository", "head_repository"))
            and re.fullmatch("[0-9a-f]{40}", run.get("head_sha") or "")
            and all(natural(run.get(k)) for k in ("id", "run_attempt", "run_number"))
            and run["run_number"] < current_number)


def samples(run, payload):
    jobs = payload["jobs"]
    if not isinstance(jobs, list) or len(jobs) > 100 or len(jobs) != payload["total_count"]:
        return []
    found, seen = [], set()
    for job in jobs:
        match = JOB.fullmatch(job.get("name", ""))
        if not match:
            continue
        shard, device, inventory = match.groups()
        if (shard not in split_pilot.IDS or shard in seen or job.get("run_id") != run["id"]
                or job.get("head_sha") != run["head_sha"] or job.get("head_branch") != "main"
                or job.get("run_attempt", run["run_attempt"]) != run["run_attempt"]
                or job.get("status") != "completed" or job.get("conclusion") != "success"
                or "miles-ci" not in job.get("labels", [])):
            return []
        # Record occupied job time (setup + tests + cleanup), not CPU time or
        # invented per-test durations. Whole groups keep their own fresh Mac.
        times = [datetime.fromisoformat(job[k].replace("Z", "+00:00")) for k in ("started_at", "completed_at")]
        if any(t.tzinfo is None for t in times):
            return []
        seconds = (times[1] - times[0]).total_seconds()
        if not 0 < seconds <= 3600:
            return []
        found.append((device, shard, inventory, seconds))
        seen.add(shard)
    return found


def history(env, get=api):
    if (env.get("GITHUB_REPOSITORY"), env.get("GITHUB_REF"), env.get("GITHUB_EVENT_NAME"),
        env.get("GITHUB_WORKFLOW_REF")) != (
            REPO, "refs/heads/main", "workflow_dispatch", f"{REPO}/{WORKFLOW}@refs/heads/main"):
        return []
    try:
        current = int(env["GITHUB_RUN_NUMBER"])
        route = "workflows/ios-split-pilot.yml/runs?branch=main&event=workflow_dispatch&status=success&per_page=3"
        candidates = get(route)["workflow_runs"]
        data, seen = [], set()
        for r in candidates[:LIMIT]:
            if trusted_run(r, current) and r["id"] not in seen:
                seen.add(r["id"])
                payload = get(f"runs/{r['id']}/attempts/{r['run_attempt']}/jobs?per_page=100")
                data.extend(samples(r, payload))
        return data
    except (KeyError, TypeError, ValueError, AttributeError, OSError, subprocess.SubprocessError):
        # Permissions/rate limit/API drift are not reasons to skip a single test.
        print("Pilot timing history unavailable; using canonical order.", file=sys.stderr)
        return []


def orders(rows, observations):
    """Stable longest-median-first priority; unknowns follow in canonical order."""
    costs = defaultdict(lambda: defaultdict(list))
    by_id = {row["id"]: row["inventory"] for row in rows}
    for device, shard, inventory, seconds in observations:
        if by_id.get(shard) == inventory:
            costs[device][shard].append(seconds)
    return {device: {"include": sorted(rows, key=lambda r: -median(shards[r["id"]]) if r["id"] in shards else 0)}
            for device, shards in costs.items()}


def main(args):
    if args == ["profile"]:
        sha = os.environ["GITHUB_SHA"]
        identity = sim_products.fingerprint(sha)
        simulator = json.loads(os.environ["SIM_SPEC"])
        print("profile=" + profile(identity, simulator))
    elif args == ["matrix"]:
        rows = rows_for(test_shards.checkout_plan("full"))
        ranked = orders(rows, history(os.environ))
        print("matrix=" + test_shards.canonical({"include": rows}))
        print("orders=" + test_shards.canonical(ranked))
    else:
        raise ValueError("expected matrix or profile")


if __name__ == "__main__":
    main(sys.argv[1:])

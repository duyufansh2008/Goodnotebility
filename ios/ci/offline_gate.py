"""Exact offline test inventory and small, data-only PR receipts for main."""
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile

from sim_products import LOCK, fingerprint, pins, require
from test_shards import digest, partition, read_json

REPO = "duyufansh2008/Goodnotebility"
OWNER = REPO.split("/")[0]
WIDGET = "MilesWriteTests/SettingsTests/testRecentWidgetReusesOnlyUnchangedProtectedPublication"
LIVE = "MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"
CASE = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.(\w+) (test\w+)\]' (passed|skipped) \([0-9.]+ seconds?\)\.")


def inventory():
    return {case for group in partition().values() for case in group["expected"]}


def sample():
    return {"MilesWriteTests/" + s for s in Path(__file__).with_name("smoke-tests.txt").read_text().splitlines()} | {WIDGET}


def validate(summary, lines, expected):
    records = [m.groups() for line in lines if (m := CASE.fullmatch(line.rstrip("\r\n")))]
    passed = ["/".join(r[:3]) for r in records if r[3] == "passed"]
    skipped = ["/".join(r[:3]) for r in records if r[3] == "skipped"]
    require(expected and sorted(passed + skipped) == sorted(expected), "missing, extra or repeated offline test")
    require(set(skipped) <= {WIDGET}, "unexpected skipped test")
    require(summary["result"] == "Passed" and all(type(summary.get(k)) is int and summary[k] == n
            for k, n in [("passedTests", len(passed)), ("failedTests", 0), ("skippedTests", len(skipped)),
                         ("totalTestCount", len(expected)), ("expectedFailures", 0)]), "xcresult count mismatch")
    return sorted(skipped)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def inputs():
    stamp = fingerprint(os.environ["GITHUB_SHA"])
    del stamp["sha"]  # Bind commit identity separately. Simulator Debug embeds no device revision.
    stamp.update(tree=git("rev-parse", "HEAD^{tree}"), packages=pins(LOCK),
                 host=subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip(),
                 runtime="24C64", device="iPad Pro 13-inch (M4)", inventory=digest(sorted(inventory())))
    return stamp


def oid(value):
    require(isinstance(value, str) and re.fullmatch("[a-f0-9]{40}", value), "bad git id")
    return value


def number(value):
    require(type(value) is int and value > 0, "bad id")
    return value


def api(path, binary=False):
    data = subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"], timeout=12, stderr=subprocess.DEVNULL)
    return data if binary else json.loads(data)


def read_receipt(raw):
    require(len(raw) < 65536, "oversize evidence")
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        entry, = archive.infolist()
        require(entry.filename == "offline-receipt.json" and entry.file_size < 16384, "unexpected evidence")
        return json.loads(archive.read(entry))


def candidate(sha, before, tree, get=api):
    # Use the latest PR attempt, never an earlier green run after a failure.
    pr, = get(f"commits/{oid(sha)}/pulls")
    require(pr["merged_at"] and pr["merge_commit_sha"] == sha and pr["base"]["ref"] == "main"
            and all(pr[k]["repo"]["full_name"] == REPO for k in ("base", "head")), "not a merged local PR")
    head = oid(pr["head"]["sha"])
    runs = get(f"actions/workflows/ios.yml/runs?event=pull_request&head_sha={head}&per_page=1")
    run, = runs["workflow_runs"]
    rid, attempt = number(run["id"]), number(run["run_attempt"])
    require(run["event"] == "pull_request" and run["path"] == ".github/workflows/ios.yml"
            and run["status"] == "completed" and run["conclusion"] == "success"
            and run["head_sha"] == head and all(run[k]["full_name"] == REPO for k in ("repository", "head_repository"))
            and all(run[k]["login"] == OWNER for k in ("actor", "triggering_actor")), "untrusted run")
    jobs = get(f"actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    job, = [j for j in jobs if j["name"] == "simulator"]
    require(job["run_id"] == rid and job.get("run_attempt", attempt) == attempt and job["head_sha"] == head
            and job["status"] == "completed" and job["conclusion"] == "success"
            and {"Test on iPad simulator", "Upload full PR receipt"} <=
            {s["name"] for s in job["steps"] if s["conclusion"] == "success"}, "no complete simulator gate")
    name = f"offline-pr-{attempt}"
    item, = get(f"actions/runs/{rid}/artifacts?name={name}")["artifacts"]
    require(item["name"] == name and item["expired"] is False and 0 < item["size_in_bytes"] < 65536,
            "missing or expired evidence")
    receipt = read_receipt(get(f"actions/artifacts/{number(item['id'])}/zip", True))
    require(receipt["version"] == 1 and receipt["run"] == rid and receipt["attempt"] == attempt
            and receipt["pr"] == number(pr["number"]) and receipt["head"] == head
            and receipt["base"] == oid(before) and receipt["inputs"]["tree"] == oid(tree)
            and receipt["skipped"] in ([], [WIDGET]), "mismatched receipt")
    merge = get("git/commits/" + oid(receipt["merge"]))
    require(merge["sha"] == receipt["merge"] and merge["tree"]["sha"] == tree
            and [p["sha"] for p in merge["parents"]] == [before, head], "different merge parents/tree")
    return receipt


def fetch():
    env = os.environ
    try:
        require(env["GITHUB_EVENT_NAME"] == "push" and env["GITHUB_REF"] == "refs/heads/main"
                and env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_RUN_ATTEMPT"] == "1",
                "not a first main push")
        sha, base = env["GITHUB_SHA"], env["PUSH_BEFORE"]
        require(git("rev-parse", "HEAD") == sha and git("rev-parse", "HEAD^1") == base, "moved base")
        proof = candidate(sha, base, git("rev-parse", "HEAD^{tree}"))
        path = Path(env["RUNNER_TEMP"]) / ("prior-" + env["GITHUB_RUN_ID"] + ".json")
        with path.open("x") as f:
            json.dump(proof, f)
        with open(env["GITHUB_ENV"], "a") as f:
            print("MILES_PRIOR_RECEIPT=" + str(path), file=f)
    except Exception as error:
        print(f"No eligible PR evidence ({type(error).__name__}), running full XCTest.")


def promotion():
    env = os.environ
    if (env.get("GITHUB_EVENT_NAME"), env.get("GITHUB_REF"), env.get("GITHUB_REPOSITORY")) != (
            "push", "refs/heads/main", REPO) or not env.get("MILES_PRIOR_RECEIPT"):
        return None
    try:
        proof = read_json(Path(env["MILES_PRIOR_RECEIPT"]))
        if proof["inputs"] == inputs() and sample() <= inventory():
            return number(proof["run"])
    except Exception as error:
        print(f"Input check unavailable ({type(error).__name__}), running full XCTest.")
    return None


def record(out):
    reused = out / "reused-run"
    with (out / "xcodebuild.log").open(errors="replace") as log:
        skipped = validate(read_json(out / "summary.json"), log, sample() if reused.exists() else inventory())
    env = os.environ
    if reused.exists():
        rid = number(int(reused.read_text()))
        with open(env["GITHUB_OUTPUT"], "a") as f:
            print(f"reused={rid}", file=f)
        with open(env["GITHUB_STEP_SUMMARY"], "a") as f:
            print(f"同树完整离线回归 [运行 {rid}](https://github.com/{REPO}/actions/runs/{rid})，"
                  f"本次重新验证冒烟与组件用例，跳过 {len(skipped)} 项。不能作为发布证明。", file=f)
    elif env["GITHUB_EVENT_NAME"] == "pull_request":
        try:
            pr = read_json(Path(env["GITHUB_EVENT_PATH"]))["pull_request"]
            base, head = oid(pr["base"]["sha"]), oid(pr["head"]["sha"])
            merge = oid(env["GITHUB_SHA"])
            require(git("show", "-s", "--format=%H %P", "HEAD").split() == [merge, base, head], "not PR merge")
            proof = dict(version=1, inputs=inputs(), run=int(env["GITHUB_RUN_ID"]),
                         attempt=int(env["GITHUB_RUN_ATTEMPT"]), pr=pr["number"],
                         base=base, head=head, merge=merge, skipped=skipped)
            (out / "offline-receipt.json").write_text(json.dumps(proof))
            with open(env["GITHUB_OUTPUT"], "a") as f:
                print("receipt=true", file=f)
        except Exception as error:
            print(f"Cannot promote this result ({type(error).__name__}), main must test independently.")


if __name__ == "__main__":
    if sys.argv[1:] == ["fetch"]:
        fetch()
    else:
        record(Path(sys.argv[1]))

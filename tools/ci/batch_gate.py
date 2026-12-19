"""Materialize an approved batch only inside a disposable Actions checkout."""
import json
import os
from pathlib import Path
import subprocess
import sys

from merge_batch import need, plan


def revision():
    return subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()


def main(mode):
    env = os.environ
    need(env["GITHUB_EVENT_NAME"] == "workflow_dispatch" and env["GITHUB_REF"] == "refs/heads/main"
         and env["GITHUB_REPOSITORY"] == "duyufansh2008/Goodnotebility" and mode in ("prepare", "confirm"),
         "manual main job only")
    numbers = [int(v) for v in env["BATCH_PRS"].split(",")]
    state = Path(env["RUNNER_TEMP"]) / "reviewed-batch.json"
    candidate = plan(env["GITHUB_REPOSITORY"], numbers, ".", materialize=mode == "prepare")
    need(candidate["base"] == env["GITHUB_SHA"], "main moved")
    sha = candidate["combined_commit"]
    if mode == "prepare":
        need(revision() == candidate["base"], "wrong checkout")
        with state.open("x") as stream:
            json.dump(candidate, stream)
        subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "checkout", "--detach", sha], check=True)
    else:
        need(json.loads(state.read_text()) == candidate, "expired batch evidence")
    need(revision() == sha, "wrong batch checkout")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--"], check=True)
    with open(env["GITHUB_STEP_SUMMARY"], "a") as f:
        print(f"{mode} 批次 {numbers}，受测提交 {sha}，源码树 {candidate['combined_tree']}，"
              f"计划 {candidate['plan_sha256']}。不更新主分支。", file=f)


if __name__ == "__main__":
    main(sys.argv[1])

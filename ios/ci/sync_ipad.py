"""Explicit owner operation: test one committed snapshot, push a topic branch, post coverage."""
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from local_ipad import CONTEXT, OWNER, REPO, git, receipt, require


def preflight():
    branch = git("branch", "--show-current")
    require(branch and branch not in ("main", "feature/write-ios") and not branch.startswith("release/"),
            "use a topic branch")
    require(not git("status", "--porcelain"), "commit or set aside outstanding changes first")
    urls = {f"https://github.com/{REPO}", f"git@github.com:{REPO}"}
    for flags in ([], ["--push"]):
        require(git("remote", "get-url", *flags, "--all", "origin").removesuffix(".git") in urls,
                "unexpected remote")
    require(subprocess.check_output(["gh", "api", "user", "--jq", ".login"], text=True).strip() == OWNER,
            "only the repository owner can publish local results")
    return branch, git("rev-parse", "HEAD")


def publish(snapshot, branch, head):
    require(not os.getenv("GITHUB_ACTIONS"), "local operation only")
    require((branch, head) == preflight(), "branch or commit changed during testing")
    proof = receipt(snapshot, head, time.time())
    ref = "refs/heads/" + branch
    # Never force, merge, push tags or alter main.
    subprocess.run(["git", "push", "--no-follow-tags", "origin", head + ":" + ref], check=True)
    require(git("ls-remote", "--refs", "origin", ref).split() == [head, ref], "remote changed")
    subprocess.run(["gh", "api", f"repos/{REPO}/statuses/{head}", "--silent",
                    "-f", "state=success", "-f", "context=" + CONTEXT,
                    "-f", "description=" + proof], check=True)
    print(f"{branch} {head}，真机可复用项 / 离线清单 {proof.split()[1]}")


def main(runner, *selectors):
    require(not os.getenv("GITHUB_ACTIONS"), "local operation only")
    branch, head = preflight()
    with tempfile.TemporaryDirectory(prefix="ipad-check-") as directory:
        snapshot = Path(directory)
        with tempfile.TemporaryFile() as archive:
            subprocess.run(["git", "archive", head, "ios", "shared"], stdout=archive, check=True)
            archive.seek(0)
            subprocess.run(["tar", "-xf", "-", "-C", directory], stdin=archive, check=True)
        (snapshot / "revision").write_text(head)
        (snapshot / "xcode.txt").write_bytes(subprocess.check_output(["xcodebuild", "-version"]))
        (snapshot / "start").write_text(str(int(time.time())))
        # The host adapter builds the isolated app, never the installed production identity.
        result = snapshot / "result"
        try:
            subprocess.run([str(Path(runner).resolve()), *selectors], check=True,
                           env=dict(os.environ, GOODNOTE_PROJECT=directory, GOODNOTE_RESULT_DIR=str(result)))
            publish(snapshot, branch, head)
        finally:
            if result.is_dir():
                dest = Path(tempfile.mkdtemp(prefix="iPad-result-"))
                shutil.move(str(result), str(dest / "result"))
                print("本地结果目录", dest / "result")


if __name__ == "__main__":
    main(*sys.argv[1:])

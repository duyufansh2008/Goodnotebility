"""Prove only the read set of 'shard_schedule.py matrix' on a clean pilot checkout.

Not a build input manifest, a test result, or permission to run an untrusted ref.
The checkout and caller are trusted by the manual pilot's authorize job.
"""
import os
from pathlib import Path
import re
import subprocess
import sys

# Only these reviewed helpers execute during the matrix subcommand. Their read
# closure is the directories below (including dynamically discovered new cases).
# Unrelated CI tests/docs can change without opting a new reader into this lane.
HELPERS = {
    "check-test-plans.py": "3fc1962f69e5595d223f2f84462f9ac3a61acb62",
    # Imported by pr_tests; full matrix planning never calls its project reader.
    "native_membership.py": "61e5f79f8416f334d76e59055b6b99de452d945e",
    "pr_impact.py": "00db06c0ff8ea7f97b2f0c76f01ade788e8d9b36",
    # Existing namesake of a standard module; do not silently trust changed code.
    "profile.py": "13854000cc10ef17101fad3c1f817eb7836d2327",
    "pr_tests.py": "2f6ad4e50311d67205d21d8c94f8a7daa35ab6d0",
    "shard_schedule.py": "6aaf86db80e4ea4db3a63ba7dae452a829d895a3",
    "sim_products.py": "51a8db2f6f77f906f2f1ea2615736bcab3b27749",
    "split_pilot.py": "436c79e5be5c553e93c2fdd61f70c6f7474d65c5",
    "test_shards.py": "92bfe6b0a0df69e770eec03bd8d84bba08bb1319",
    "xctest_sources.py": "ed628a9f3f0b6023d7a8de2fb69ede4eefd24f27",
}
ROOTS = ("ios/ci", "ios/MilesWriteTests", "ios/MilesWriteUITests", "ios/TestPlans",
         "ios/MilesWrite.xcodeproj/xcshareddata/xcschemes")


def prove(sha):
    def git(*args):
        return subprocess.check_output(["git", *args], timeout=20)

    if not re.fullmatch(r"[0-9a-f]{40}", sha) or git("rev-parse", "HEAD").strip().decode() != sha:
        return False
    helpers = {}
    protected = sys.stdlib_module_names | {name[:-3] for name in HELPERS} | {"sitecustomize", "usercustomize"}
    for record in git("ls-tree", "-z", sha + ":ios/ci").split(b"\0")[:-1]:
        meta, name = record.split(b"\t", 1)
        name = os.fsdecode(name)
        if name in HELPERS:
            helpers[name] = meta.split()[2].decode()
        elif (name.split(".", 1)[0] in protected and
              (meta.split()[1] == b"tree" or name.endswith((".py", ".pyc", ".so")))):
            return False  # New module/package could mask a reviewed import.
    if helpers != HELPERS:
        return False
    # Compare the tree, not just what a sparse filesystem glob happened to find.
    # Reject symlinks/submodules, missing directories, any skipped index entry
    # and any extra untracked files (including ignored files in these roots).
    expected = set()
    for root in ROOTS:
        entries = git("ls-tree", "-rz", sha, "--", root).split(b"\0")
        if not entries[0]:
            return False
        for record in entries[:-1]:
            meta, name = record.split(b"\t", 1)
            if meta.split()[:2] not in ([b"100644", b"blob"], [b"100755", b"blob"]):
                return False
            expected.add(name)
    actual = git("ls-files", "-tz", "--", *ROOTS).split(b"\0")[:-1]
    if set(actual) != {b"H " + p for p in expected} or git("ls-files", "-oz", "--", *ROOTS):
        return False
    if any(not Path(os.fsdecode(p)).is_file() for p in expected):
        return False
    return subprocess.run(["git", "diff", "--quiet", "--no-ext-diff", sha, "--", *ROOTS],
                          timeout=20).returncode == 0


if __name__ == "__main__":
    try:
        ok = len(sys.argv) == 2 and prove(sys.argv[1])
    except (OSError, ValueError, subprocess.SubprocessError):
        ok = False
    print("Verified pilot matrix inputs." if ok else "Use a fresh full checkout for the pilot matrix.")
    sys.exit(0 if ok else 1)

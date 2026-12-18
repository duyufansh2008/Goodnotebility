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
    "check-test-plans.py": "c5bcc94ac940b9ea7f7449df5a32e4a765e9a74d",
    # Imported by pr_tests; full matrix planning never calls its project reader.
    "native_membership.py": "057e771ccbe51c60729315e0644fa127094dc253",
    "pr_impact.py": "081683f4c07e25ad9936c198c891643c1305690d",
    # Existing namesake of a standard module; do not silently trust changed code.
    "profile.py": "13854000cc10ef17101fad3c1f817eb7836d2327",
    "pr_tests.py": "04c7d2b602476bfe3478358afac353d7984b8d47",
    "shard_schedule.py": "b4c9acb46009c9d5e8086ed351da542657da52d9",
    "sim_products.py": "06ec6ba944e10f9287b425585ab452dfcacbd50d",
    "split_pilot.py": "ee596b7cb4be3dec2eb70fbe48251111389028ba",
    "test_shards.py": "f26243a1a69e36165c7c3e268ab74a26a9b98ec7",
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

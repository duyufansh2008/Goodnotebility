"""Choose work for the checked-out PR merge. Emit only fixed boolean outputs."""
from pathlib import Path
import os
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
ALL = frozenset({"web", "server", "shared", "ci", "simulator", "device"})
NATIVE = {"simulator", "device"}
BROWSER = {"web", "shared"}
SERVER = {"server", "shared"}
WEB_CHECKS = BROWSER | SERVER
# server/access.mjs validates incoming objects via src/ink/ink.ts and restores
# the journal via shared/journal-layout.ts. Both load these browser modules.
# Keep explicit paths for removed inputs too, without running a bundler to plan.
SERVER_WEB_INPUTS = frozenset({
    "src/assistant/intelligent-answer.ts", "src/documents/documents.ts", "src/voice/recording.ts",
    "src/canvas/rotation.ts", "src/render/raster.ts", "src/text/text.ts",
    "src/text/canvas-math.ts", "src/text/canvas-math-renderer.ts",
    "src/text/math-syntax.ts", "src/text/rich-text.ts",
})
# Device dependencies and packaging inputs. Changes here must compile the
# unsigned device build, which runs ios/ci/package.sh itself, so none of these
# paths may enter MAINTENANCE or the maintenance fast path.
DEVICE_FILES = {"ios/Podfile", "ios/Podfile.lock", "ios/ci/device-mode.sh", "ios/ci/sign.sh",
                "ios/ci/archive-store.sh", "ios/ci/package.sh"}
# These files jointly define the default test targets. Run the ownership and
# scheme checks on their own edits, in addition to the normal native jobs.
TEST_TARGET_FILES = {"ios/MilesWrite.xcodeproj/project.pbxproj",
                     "ios/MilesWrite.xcodeproj/xcshareddata/xcschemes/MilesWrite.xcscheme"}
STATIC_IOS = {"ios/ci/icons.mjs", "ios/ci/tutor.mjs", "ios/ci/journal.mjs", "ios/ci/check-ink-model.ts",
              "ios/ci/check-test-plans.py"}
CI_TEST = re.compile(r"ios/ci/test_[a-z_]+\.py$")
NATIVE_NOTE = re.compile(r"changes/(ios|development)/[a-f0-9]{32}\.md")
MAINTENANCE = {
    ".github/workflows/mac-storage.yml", "tools/ci/mac_storage.py",
    "tools/agents/parallel.py", "tools/agents/health.py", "tools/agents/sources.py",
    "tools/ci/changelog.py", ".github/workflows/changelog.yml",
    ".github/workflows/guides.yml", ".github/workflows/engineering-health.yml",
    ".github/workflows/ios-backlog.yml", "tools/ci/backlog.py",
    "tools/ci/mac-cache.sh", "tools/ci/mac_host_preflight.py", "ios/ci/native_slot.py",
    ".github/workflows/ios-batch.yml", ".github/workflows/ios-main-simulator.yml",
    ".github/workflows/ios-merge-preview.yml",
    ".github/workflows/ios-auto-batch.yml", "tools/ci/batch_rules.py", "tools/ci/batch_queue.py",
    "tools/ci/integration.py", "tools/ci/auto_batch.py", "tools/ci/merge_batch.py", "tools/ci/device-checks.sh",
    ".github/workflows/ios.yml", ".github/workflows/ios-split-pilot.yml",
    ".github/workflows/ios-recheck.yml", ".github/workflows/checks.yml",
    ".github/workflows/pr-description.yml", ".github/workflows/light-runners.yml",
    ".github/actionlint.yaml", "tools/ci/install-light-runners.sh",
    "tools/ci/pr_scope.py", "tools/ci/prove_plan_checkout.py", "tools/ci/recheck_queue.py",
    "ios/ci/cached_xcodebuild.py", "ios/ci/warm_dependencies.py", "ios/ci/pr_tests.py", "ios/ci/pr_impact.py",
    "ios/ci/native_membership.py", "ios/ci/test.sh", "ios/ci/recheck.py", "ios/ci/recheck_products.py",
    "ios/ci/recheck_pair.py", "ios/ci/parallel_gate.py",
}


def excluded_guides(diff, revision):
    """Only regular instructions proven absent from the synchronized targets."""
    changed = []
    for status, path in diff or []:
        if status not in {"A", "M"}:
            return False
        if (NATIVE_NOTE.fullmatch(path) or path in {"AGENTS.md", "ios/AGENTS.md", "tools/ci/test_module_docs.py"}
                or re.fullmatch(r"docs/[a-zA-Z0-9_-]+\.md", path)):
            continue
        if not re.fullmatch(r"ios/(?:MilesWrite(?:/[A-Za-z0-9_]+)?|MilesWrite(?:UI)?Tests)/AGENTS\.md", path):
            return False
        changed.append(path)
    if not changed:
        return False
    sys.path.insert(0, str(ROOT / "ios/ci"))
    try:
        from native_membership import owns
        # Validate the entire synchronized membership and explicit exceptions
        # using only the Git objects at the merge being evaluated.
        return owns(ROOT, lambda _, *args: git(*args), revision, {}, guides=changed)
    except ImportError:
        return False
    finally:
        sys.path.pop(0)


def maintenance_only(diff):
    # Limit the fast path to CI routing and its fixtures. Product tests,
    # packaging, proof, test plans, shared resources and unknown edits stay out.
    found = False
    for status, path in diff or []:
        if status not in ("A", "M") or not re.fullmatch(r"[A-Za-z0-9_./-]+", path):
            return False
        if path in DEVICE_FILES or path in TEST_TARGET_FILES:
            return False
        if (path in {"CHANGELOG.md", "AGENTS.md", "README.md", "ios/AGENTS.md", ".github/PULL_REQUEST_TEMPLATE.md"}
                or (path.startswith("docs/") and path.endswith(".md")) or NATIVE_NOTE.fullmatch(path)):
            continue
        if path not in MAINTENANCE and not re.fullmatch(r"(tools|ios)/ci/test_[a-z_]+\.py", path):
            return False
        if path in {"ios/ci/test_shards.py", "ios/ci/test_main_simulator.py"}:
            return False
        found = True
    return found


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args], stderr=subprocess.DEVNULL)


def changes(base, head, sha, *, push=False):
    if not all(re.fullmatch("[a-f0-9]{40}", s) for s in ((base, sha) if push else (base, head, sha))):
        return None
    try:
        commit = git("show", "-s", "--format=%H %P", "HEAD").decode().split()
        if push:
            if len(commit) not in (2, 3) or commit[:2] != [sha, base]:
                return None
        elif commit != [sha, base, head]:
            return None
        data = git("diff", "--name-status", "--no-renames", "-z", base, sha, "--")
        if not data.endswith(b"\0"):
            return None
        parts = data[:-1].decode().split("\0")
        if len(parts) % 2 or not all(s in ("A", "M", "D") for s in parts[::2]):
            return None
        return list(zip(parts[::2], parts[1::2]))
    except (OSError, UnicodeError, subprocess.CalledProcessError):
        return None


def scope(diff):
    if not diff:
        return ALL
    lanes = set()
    for status, p in diff:
        if not p or any(ord(c) < 32 for c in p) or status not in ("A", "M", "D"):
            return ALL
        if p.startswith(("docs/", ".agents/", "changes/")) or re.fullmatch(r"(?:ios/|server/|src/|ios/ci/)?[^/]+\.md", p):
            continue
        if p in DEVICE_FILES:
            lanes |= {"device", "ci"}
        elif p.startswith("ios/MilesWrite/Assets.xcassets/"):
            lanes |= {"device", "shared"}
        elif p in STATIC_IOS:
            lanes |= {"shared", "ci"}
        elif CI_TEST.fullmatch(p) and p not in {"ios/ci/test_shards.py", "ios/ci/test_main_simulator.py"}:
            lanes.add("ci")
        elif p.startswith(("ios/MilesWriteTests/", "ios/MilesWriteUITests/", "ios/TestPlans/")):
            lanes.add("simulator")
            if p == "ios/MilesWriteTests/InkModelTests.swift":
                lanes.add("shared")
        elif p.startswith("ios/"):
            lanes |= NATIVE
            if p.startswith("ios/ci/") or p in TEST_TARGET_FILES:
                lanes.add("ci")
            if p.endswith((".json", ".xcstrings")):
                lanes.add("shared")
        elif p in {"tools/ci/pr_scope.py", "tools/ci/mac-cache.sh", "tools/ci/mac_host_preflight.py"}:
            return ALL
        elif p.startswith((".github/workflows/ios", ".github/actions/ios")):
            lanes |= NATIVE | {"ci"}
        elif p == ".github/workflows/checks.yml":
            lanes |= WEB_CHECKS | {"ci"}
        elif p.startswith(("tools/ci/", "tools/agents/", ".github/")):
            lanes.add("ci")
        elif p == "shared/tutor-prompts.json":
            lanes |= NATIVE | WEB_CHECKS
        elif p.startswith(("server/", "tests/server/")):
            lanes |= SERVER
        elif p in SERVER_WEB_INPUTS or p.startswith(("shared/", "src/ink/", "src/locales/", "tests/fixtures/", "scripts/")):
            lanes |= WEB_CHECKS
        elif p.startswith(("src/", "tests/", "assets/", "compat/", "public/")):
            lanes |= BROWSER
        else:
            lanes |= WEB_CHECKS
    return lanes


def main():
    env = os.environ
    pr = env["GITHUB_EVENT_NAME"] == "pull_request"
    main_push = env["GITHUB_EVENT_NAME"] == "push" and env.get("GITHUB_REF") == "refs/heads/main"
    diff = None
    if pr:
        diff = changes(env.get("PR_BASE_SHA", ""), env.get("PR_HEAD_SHA", ""), env["GITHUB_SHA"])
    elif main_push:
        diff = changes(env.get("PUSH_BEFORE", ""), "", env["GITHUB_SHA"], push=True)
    fast = maintenance_only(diff) or excluded_guides(diff, env.get("GITHUB_SHA", ""))
    if fast:
        lanes = {"ci"}
    elif pr:
        lanes = scope(diff)
    else:
        lanes = ALL if main_push and (not diff or "ci" in scope(diff)) else NATIVE | WEB_CHECKS
    if pr and sys.argv[1] == "native" and lanes & NATIVE:
        # Omit the duplicate Release build only for reviewed, ordinary Swift edits.
        # The simulator still builds the application, then runs smoke + impacted suites.
        sys.path.insert(0, str(ROOT / "ios/ci"))
        from pr_tests import from_merge
        if diff and "device" in lanes and "simulator" in lanes and narrow_sources(diff, env["PR_BASE_SHA"]):
            if from_merge(ROOT, env["PR_BASE_SHA"], env["PR_HEAD_SHA"]):
                lanes = lanes - {"device"}
    selected = lanes & (NATIVE if sys.argv[1] == "native" else ALL - NATIVE)
    message = "本次检查范围为 " + (", ".join(sorted(selected)) or "基础校验")
    if fast:
        message += "（仅维护工程脚本或已排除的开发说明，跳过应用编译、模拟器和浏览器）"
    if pr and not diff:
        message += "（无法验证合并快照，执行完整检查）"
    print(message)
    with open(env["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(message, file=summary)
    with open(env["GITHUB_OUTPUT"], "a") as output:
        for lane in sorted(ALL):
            print(f"{lane}={str(lane in selected).lower()}", file=output)


def narrow_sources(diff, base):
    candidates = [p for _, p in diff if p.startswith("ios/MilesWrite/")]
    if not candidates or any(status != "M" for status, p in diff if p in candidates):
        return False
    try:
        return all(re.fullmatch(r"ios/MilesWrite/[A-Za-z]+/[A-Za-z0-9_]+\.swift", p)
                   and b"#if" not in git("show", base + ":" + p)
                   and b"#if" not in git("show", "HEAD:" + p) for p in candidates)
    except (OSError, subprocess.CalledProcessError):
        return False


if __name__ == "__main__":
    main()

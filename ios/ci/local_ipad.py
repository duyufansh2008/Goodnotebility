"""Owner-attested physical iPad results for one same-tree PR, never main or release."""
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import zlib

from offline_gate import CASE, OWNER, REPO, REPO_ID, inventory, validate
from parallel_gate import only, selected_cases, verify_methods
from test_shards import SHA, digest, read_json, require

CONTEXT = "iOS / local iPad XCTest"
TTL = 72 * 3600
PROFILE = ("27C47", "24C65", "iPad Pro 13-inch (M4)")
# These two must run against disposable simulator data. The isolated app also
# deliberately omits URL registrations, unlike the real application target.
SIMULATOR = {
    "MilesWriteUITests/SettingsNavigationTests/testLocalHistoryRestoresAnIndependentCopyWithoutOverwritingTheNotebook",
    "MilesWriteUITests/SettingsNavigationTests/testRestoringFromSettingsKeepsTheWorkingNotebookAcrossRelaunch",
}
HOST_ONLY = {"MilesWriteTests/CloudTests/testGoogleCallbackRegisteredBesideNativeScheme"}


def encode(head, available, passed, end):
    """Short, data-only commit status. No UDID, local path, test attachments or URLs."""
    require(SHA.fullmatch(head) and passed and passed <= available - HOST_ONLY - SIMULATOR, "invalid cases")
    names = sorted(available)
    mask = sum(1 << i for i, name in enumerate(names) if name in passed)
    data = mask.to_bytes((len(names) + 7) // 8, "little")
    token = base64.urlsafe_b64encode(zlib.compress(data)).decode().rstrip("=")
    # Bind the index mapping and toolchain to the immutable Git commit.
    tag = digest([PROFILE, head, end, names, token])[:24]
    value = f"v1 {len(passed)}/{len(names)} {end} {tag} {token}"
    require(len(value) <= 140, "selection too fragmented for one status")
    return value


def decode(value, head, available, now):
    require(isinstance(value, str) and len(value) <= 140, "missing receipt")
    _, _, ts, _, token = value.split(" ")
    require(re.fullmatch(r"[0-9]{10}", ts) and 0 <= now - int(ts) <= TTL, "expired receipt")
    size = (len(available) + 7) // 8
    stream = zlib.decompressobj()
    raw = stream.decompress(base64.urlsafe_b64decode(token + "==="), size + 1)
    require(stream.eof and not stream.unused_data and len(raw) == size, "invalid bitmap")
    bits = int.from_bytes(raw, "little")
    passed = {name for i, name in enumerate(sorted(available)) if bits & (1 << i)}
    require(value == encode(head, available, passed, int(ts)), "different checkout, profile or selection")
    return passed


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def current_merge():
    env = os.environ
    require(env["GITHUB_EVENT_NAME"] == "pull_request" and env["GITHUB_REPOSITORY"] == REPO
            and env["GITHUB_REPOSITORY_ID"] == str(REPO_ID)
            and env["GITHUB_ACTOR"] == env["GITHUB_TRIGGERING_ACTOR"] == OWNER, "not an owner PR")
    pr = read_json(Path(env["GITHUB_EVENT_PATH"]))["pull_request"]
    base, head = pr["base"]["sha"], pr["head"]["sha"]
    require(pr["base"]["ref"] == "main" and pr["draft"] is False and pr["user"]["login"] == OWNER
            and pr["head"]["repo"]["id"] == REPO_ID and pr["head"]["repo"]["full_name"] == REPO
            and SHA.fullmatch(base) and SHA.fullmatch(head), "untrusted PR")
    require(git("show", "-s", "--format=%H %P", "HEAD").split() == [env["GITHUB_SHA"], base, head]
            and git("rev-parse", "HEAD^{tree}") == git("rev-parse", head + "^{tree}"), "different merge tree")
    return head


def latest(statuses, head, available, now):
    # GitHub returns newest first. A failed replacement invalidates the older proof.
    status = next((s for s in statuses if s["context"] == CONTEXT), None)
    if not status or status["state"] != "success" or status["creator"]["login"] != OWNER:
        return None
    decode(status["description"], head, available, now)
    return status["description"]


def lookup():
    try:
        head = current_merge()
        rows = json.loads(subprocess.check_output(
            ["gh", "api", f"repos/{REPO}/commits/{head}/statuses?per_page=100"], timeout=20))
        if not rows:
            return
        proof = latest(rows, head, inventory(), time.time())
        if proof:
            with open(os.environ["GITHUB_OUTPUT"], "a") as out:
                print("proof=" + proof, file=out)
    except Exception as error:
        print(f"本地回执未命中，沿用原检查（{type(error).__name__}）。")


def difference(selectors):
    head = current_merge()
    available = inventory()
    required = selected_cases(selectors, available)
    credited = decode(os.environ["MILES_IPAD_PROOF"], head, available, time.time()) & required
    return required, credited, required - credited


def subtract(out, selectors):
    try:
        required, credited, left = difference(selectors)
    except Exception as error:
        print(f"回执已失效，执行原计划（{type(error).__name__}）。")
        return
    if not credited:
        return
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(f"本次 PR 计划 {len(required)} 项，复用仓库所有者在同一提交的真机通过结果 {len(credited)} 项，"
              f"模拟器需补测 {len(left)} 项。仅限当前 PR，不生成主线或发布凭据。", file=summary)
    # Only emit locally enumerated selectors. An empty list must never mean 'test everything'.
    (out / "remaining.txt").write_text("".join(s + "\n" for s in only(left)) if left else "")


def verify(out, selectors):
    required, credited, left = difference(selectors)
    require(credited and left, "no partial coverage")
    with (out / "xcodebuild.log").open(errors="replace") as log:
        validate(read_json(out / "summary.json"), log, left)
    print(f"已逐项核对 {len(required)} 项，其中真机 {len(credited)} 项，模拟器 {len(left)} 项。")


def receipt(snapshot, head, now):
    """Run locally on a fresh git archive and its single successful result bundle."""
    require((snapshot / "revision").read_text().strip() == head and SHA.fullmatch(head), "wrong revision")
    require((snapshot / "xcode.txt").read_text().splitlines() == ["Xcode 27.3", "Build version " + PROFILE[0]],
            "unexpected Xcode")
    out = snapshot / "result"
    bundle = out / "Test.xcresult"
    summary = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)]))
    config, = summary["devicesAndConfigurations"]
    d = config["device"]
    require((d["platform"], d["architecture"], d["modelName"], d["osVersion"], d["osBuildNumber"])
            == ("iOS", "arm64", PROFILE[2], "27.3", PROFILE[1]), "different device")
    end = int(summary["finishTime"])
    require(int((snapshot / "start").read_text()) <= summary["startTime"] <= summary["finishTime"] <= now
            and now - end <= TTL, "stale test result")
    lines = (out / "xcodebuild.log").read_text(errors="replace").splitlines()
    cases = {"/".join(m.groups()[:3]) for line in lines if (m := CASE.fullmatch(line))}
    # The owner can run this helper from a separate CI worktree. Always index
    # methods from the tested archive, never the helper's branch.
    available = set(json.loads(subprocess.check_output(
        [sys.executable, "-I", "-B", "-c",
         "import sys,json;sys.path.insert(0,'ios/ci');from offline_gate import inventory;"
         "print(json.dumps(sorted(inventory())))"], cwd=snapshot)))
    require(cases and cases <= available and summary["result"] == "Passed" and summary["failedTests"] == 0
            and summary["expectedFailures"] == 0 and summary["totalTestCount"] == len(cases), "invalid result")
    skipped = {"/".join(m.groups()[:3]) for line in lines if (m := CASE.fullmatch(line)) and m[4] == "skipped"}
    require(skipped <= SIMULATOR and summary["skippedTests"] == len(skipped)
            and summary["passedTests"] == len(cases - skipped), "unexpected skips")
    verify_methods(bundle, cases, skipped)
    return encode(head, available, cases - skipped - HOST_ONLY - SIMULATOR, end)


if __name__ == "__main__":
    if sys.argv[1:] == ["lookup"]:
        lookup()
    elif sys.argv[1] in ("subtract", "verify"):
        (subtract if sys.argv[1] == "subtract" else verify)(Path(sys.argv[2]), sys.argv[3:])
    else:
        sys.exit("expected lookup, subtract or verify")

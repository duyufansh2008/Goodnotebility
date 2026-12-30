"""Route a verified PR merge, never branch builds, tags or the main gate."""
import json
import os
from pathlib import Path
import re
import subprocess

from pr_scope import NATIVE_NOTE, changes


NOTES = {"CHANGELOG.md", "ios/CHANGELOG.md"}
SWIFT = re.compile(r"ios/(?:MilesWrite|MilesWriteTests|MilesWriteUITests)/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.swift")
STRINGS = re.compile(r"ios/MilesWrite/[A-Za-z0-9_]+\.xcstrings")
RISK = re.compile(r"storage|sync/|account|auth|backup|migrat|archive|recover|restore|persist|"
                  r"save|store|vault|privacy|keychain|serializ|codec|cloud|drive|format|isolation|"
                  r"documents/|inkmodel|boardmodel|workspace|session|database|"
                  r"/(?:CanvasSaving|CanvasReader|EditorScenes|DeskLifecycle|StudyAccess|"
                  r"DeskSystemActions|SystemPreferences|StudyIntents|WritingDesk|DeskSharing|"
                  r"DeskNavigation|DeskQuestionPlayback|TutorAttachments|TutorHistory)\.swift$", re.I)


def native_input(path):
    return bool(SWIFT.fullmatch(path) or STRINGS.fullmatch(path))


def policy(paths):
    # Keep fragments in the tree and collision checks. Only legacy logs may overlap.
    files = {p for p in paths if p not in NOTES and not NATIVE_NOTE.fullmatch(p)}
    if not files or not all(native_input(p) for p in files):
        return "direct"
    if len(files) > 10 or any(RISK.search(p) for p in files):
        return "full"
    return "batch" if any(SWIFT.fullmatch(p) for p in files) else "direct"


def urgent(title, ref, labels):
    return bool({"ios-urgent", "ios-solo", "ios-release"}.intersection(labels)
                or re.search("【紧急】|【单独验证】|【发布候选】", title)
                or ref.startswith(("hotfix/", "release/")))


def route(pr, diff, enabled, *, local_ipad=False):
    if pr["base"]["ref"] != "main":
        return "direct"
    if enabled and pr["draft"]:
        return "draft"
    if not diff or urgent(pr["title"], pr["head"]["ref"], [item["name"] for item in pr["labels"]]):
        return "full"
    # A mixed diff is never allowed into the queue, including backlog.
    # It still needs the full gate when its native changes require one.
    if policy(path for _, path in diff if native_input(path)) == "full":
        return "full"
    if not enabled:
        return "direct"
    result = policy(path for _, path in diff)
    # A local result covers this tree only. Keep the entire batch inventory
    # and device checks, but run them on this PR alone.
    if result == "batch" and (local_ipad or any(status == "D" for status, _ in diff)):
        return "full"
    return result


def main():
    env = os.environ
    pr = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text())["pull_request"]
    diff = changes(pr["base"]["sha"], pr["head"]["sha"], env["GITHUB_SHA"])
    mode = route(pr, diff, env.get("BATCH_ENABLED") == "true", local_ipad=bool(env.get("MILES_IPAD_PROOF")))
    if mode == "batch":
        sources = [p for _, p in diff if SWIFT.fullmatch(p)]
        for _, path in diff:
            if not Path(path).is_file() or Path(path).is_symlink():
                mode = "full"
                break
        if mode == "batch":
            subprocess.run(["xcrun", "swiftc", "-frontend", "-parse", *sources], check=True, timeout=120)
    with open(env["GITHUB_OUTPUT"], "a") as out:
        print(f"mode={mode}", file=out)
    with open(env["GITHUB_STEP_SUMMARY"], "a") as summary:
        print({"batch": "合并快照、测试清单与 Swift 语法已核对。等待「iOS 批量回归」状态，规划通过不代表模拟器已通过。",
               "draft": "草稿只做轻量检查。转为待审后自动重新规划。",
               "full": "单独执行完整离线回归及未签名设备验证。",
               "direct": "沿用本次范围，不参加拼批。"}[mode], file=summary)


if __name__ == "__main__":
    main()

"""Best-effort diagnostics for failed test.sh invocations, never success evidence."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys


# Only include source coordinates, test identifiers and XCTest assertion names.
# Raw assertion text, compared values and machine-specific paths stay out.
CASE = r"-\[(MilesWrite(?:UI)?Tests\.\w+ test\w+)\]"
ERROR = re.compile(r"^(?:/[^:\r\n]*/)?(\w+\.swift:\d+(?::\d+)?): error: "
                   rf"(?:{CASE} : (?:(XCT(?:Assert[A-Za-z]*|Unwrap|Fail))\b)?)?")
FAILED = re.compile(rf"^Test Case '{CASE}' failed \(")
SKIPPED = re.compile(rf"^Test Case '{CASE}' skipped \([0-9.]+ seconds?\)\.$")


def observations(out):
    # The peer runs without the outer tee. Use the individual stage logs
    # before falling back to the combined log (serial runs and compiler errors).
    first, skipped = None, set()
    for name in ("priority.log", "lane-0.log", "settings.log", "peer.log", "xcodebuild.log", "device.log"):
        path = out / name
        if not path.is_file() or path.is_symlink():
            continue
        with path.open(errors="replace") as stream:
            for line in stream:
                if match := SKIPPED.match(line):
                    # The same result can occur in a stage log and its outer tee.
                    # Deduplicate only for display. The inventory gate still sees both originals.
                    skipped.add(match[1])
                elif first is None and (match := ERROR.match(line) or FAILED.match(line)):
                    first = " ".join(part for part in match.groups() if part)
    return first, sorted(skipped)


def counts(bundle):
    try:
        raw = subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)],
            stderr=subprocess.DEVNULL, timeout=5)
        summary = json.loads(raw)
        keys = ("passedTests", "failedTests", "skippedTests")
        if isinstance(summary, dict) and all(type(summary.get(k)) is int and summary[k] >= 0 for k in keys):
            return {k: summary[k] for k in keys}
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return None


def report(out, suite, phase, status):
    bundles = {path.name: counts(path) for name in ("Priority", "Test", "Settings", "Peer")
               if (path := out / (name + ".xcresult")).is_dir() and not path.is_symlink()}
    first, skipped = observations(out)
    record = dict(suite=suite, phase=phase, exitCode=status, firstFailure=first, bundles=bundles)
    lines = [f"### iPad 检查失败 · `{suite}` · {phase}（退出码 {status}）",
             f"首条错误定位到 `{first}`。" if first else "没有找到可定位的 Swift 错误或失败用例，请查看步骤日志。"]
    if skipped:
        record["skippedCases"] = skipped
        lines.extend(f"- 未运行（XCTest 跳过） `{case}`" for case in skipped)
    if not bundles:
        lines.append("没有生成 XCTest 结果包。")
    for name, result in bundles.items():
        lines.append(f"- `{name}` " + (
            f"通过 {result['passedTests']} 项，失败 {result['failedTests']} 项，跳过 {result['skippedTests']} 项。"
            if result else "无法读取结果计数。"))
    print("\n".join(lines))
    with (out / "failure-summary.json").open("x") as stream:
        json.dump(record, stream, ensure_ascii=False, indent=2)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as stream:
            print("\n".join(lines), file=stream)


if __name__ == "__main__":
    report(Path(sys.argv[1]), sys.argv[2], sys.argv[3], int(sys.argv[4]))

"""Validate every selected test on the sole device owned by this job."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

from offline_gate import LIVE, inventory, promotion, require, sample, validate

GIB = 1024**3
UI = "MilesWriteUITests/"


def device_capacity(free):
    if os.environ.get("MILES_SERIAL") == "true" or os.environ.get("MILES_SIM_POOL") == "true":
        return False
    try:
        values = subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize",
                                          "kern.memorystatus_vm_pressure_level"], text=True, timeout=5)
        cores, memory, pressure = map(int, values.split())
        return (cores >= 6 and memory >= 16 * GIB and pressure == 1 and os.getloadavg()[0] <= cores * .85
                and free[0] >= 28 and free[1] >= 48)
    except (OSError, ValueError, subprocess.SubprocessError):
        return False


def selected_cases(selectors, available):
    only = [s.removeprefix("-only-testing:") for s in selectors if s.startswith("-only-testing:")]
    require([s for s in selectors if not s.startswith("-only-testing:")] == ["-skip-testing:" + LIVE],
            "unexpected offline exclusions")
    expected = set()
    for key in only:
        group = {c for c in available if c == key or c.startswith(key + "/")}
        require(group and not (group & expected), "empty or overlapping selection")
        expected |= group
    if not only:
        expected = available
    return expected


def validate_log(log, summary, cases, report):
    with log.open(errors="replace") as lines:
        skipped = validate(summary, lines, cases)
    report(f"iPad 核对 {len(cases)} 项，通过 {summary['passedTests']} 项，跳过 {len(skipped)} 项")
    for case in skipped:
        report(f"独立文件保护探测未通过，跳过 {case}")


def device_env():
    env = dict(os.environ)
    root = Path(env["MILES_DEVICE_CACHE"])
    for key, path in (("MILES_PACKAGE_CACHE_PATH", root / "packages"),
                      ("CLANG_MODULE_CACHE_PATH", root / "modules")):
        path.mkdir(parents=True, exist_ok=True)
        env[key] = str(path)
    env["MILES_LOW_PRIORITY_DEVICE"] = "1"
    env.pop("MILES_SIMULATOR_CACHE", None)
    return env


def execute(commands, derived, free, report):
    children = []
    start = time.monotonic()
    try:
        for label, command, log, env in commands:
            with log.open("xb") as out:
                child = subprocess.Popen(command, stdout=out, stderr=subprocess.STDOUT,
                                         env=env, start_new_session=True)
            children.append((label, child, log))
        pending = {p.pid for _, p, _ in children}
        offsets, alerted = {}, set()
        while pending:
            for label, child, log in children:
                if child.pid in pending and child.pid not in alerted:
                    with log.open("rb") as messages:
                        messages.seek(offsets.get(child.pid, 0))
                        data = messages.read()
                        offsets[child.pid] = max(0, messages.tell() - 256)
                    if b": error:" in data or b"** TEST FAILED **" in data:
                        alerted.add(child.pid)
                        print(f"::error::{label} 报错，其他测试继续收集证据", flush=True)
                if child.pid in pending and child.poll() is not None:
                    pending.remove(child.pid)
                    report(f"{label} 耗时 {time.monotonic()-start:.1f} 秒，退出码 {child.returncode}")
                    if child.returncode:
                        print(f"::error::{label} 失败，保留本次日志与测试包")
            system, storage = free(derived)
            require(system >= 10 and storage >= 8, "磁盘余量不足，停止本次任务")
            if pending:
                time.sleep(2)
        return next((p.returncode for _, p, _ in children if p.returncode), 0)
    finally:
        for _, child, _ in children:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(child.pid, signal.SIGKILL)
                    child.wait()
                except ProcessLookupError:
                    pass
        for label, _, path in children:
            with path.open(errors="replace") as log:
                for line in log:
                    if label != "设备编译" or "error:" in line or "Verified unsigned" in line:
                        print(line, end="")


def run(derived, result, selectors, common, free, report, *, focused=False):
    out = Path(result).parent
    if focused:
        require(selectors and all(s.startswith("-only-testing:" + UI) for s in selectors),
                "expected a fixed UI diagnostic")
        selectors = [*selectors, "-skip-testing:" + LIVE]
    full = not any(s.startswith("-only-testing:") for s in selectors)
    prior = promotion() if full else None
    if prior:
        report(f"核对通过，引用同树完整验证 {prior}，本次重跑核心及组件测试")
        selectors = ["-only-testing:" + c for c in sorted(sample())] + ["-skip-testing:" + LIVE]
    cases = selected_cases(selectors, inventory())
    cmd = ["xcodebuild", "test-without-building", *common, "-parallel-testing-enabled", "NO",
           "-resultBundlePath", str(result), *selectors]
    log = out / "lane-0.log"
    commands = [(f"iPad（{len(cases)} 项）", cmd, log, None)]
    overlap = (not focused and not prior and os.environ.get("MILES_DEVICE_CACHE")
               and os.environ.get("MILES_OVERLAP") == "true" and device_capacity(free(derived))
               and os.environ.get("GITHUB_EVENT_NAME") in ("pull_request", "push")
               and not os.environ.get("GITHUB_REF", "").startswith("refs/tags/"))
    if overlap:
        commands.append(("设备编译", ["/usr/bin/nice", "-n", "8", "bash", "ci/package.sh", "verify"],
                         out / "device.log", device_env()))
    report(f"本次作业使用一台 iPad，设备编译{'并行' if overlap else '独立调度'}")
    status = execute(commands, derived, free, report)
    if status:
        return status
    summary = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)]))
    validate_log(log, summary, cases, report)
    (out / "lane-0.json").write_text(json.dumps(summary))
    (out / "summary.json").write_text(json.dumps(summary))
    if prior:
        (out / "reused-run").write_text(str(prior))
    if overlap:
        with open(os.environ["GITHUB_OUTPUT"], "a") as outputs:
            print("device_verified=" + os.environ["GITHUB_SHA"], file=outputs)
    return 0


if __name__ == "__main__":
    # Legacy serial jobs and direct CLI runs do not enter run(). Apply the
    # identical inventory gate to their xcresult before writing any evidence.
    out = Path(sys.argv[1])
    expected = selected_cases(sys.argv[2:], inventory())
    validate_log(out / "xcodebuild.log", json.loads((out / "summary.json").read_text()), expected, print)

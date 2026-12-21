"""Validate every selected test on the sole device owned by this job."""
from contextlib import nullcontext
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

from offline_gate import CASE, LIVE, inventory, promotion, require, sample, validate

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


class TestProgress:
    """Display observed XCTest results only. The original log and xcresult remain authoritative."""
    def __init__(self, cases, start):
        self.cases = cases
        self.ui = {case for case in cases if case.startswith(UI)}
        self.results = {}
        self.partial = {}
        self.start = self.last_print = start
        self.last_output = None

    def update(self, data, now, channel=None):
        if data:
            self.last_output = now
            *lines, tail = (self.partial.get(channel, b"") + data).split(b"\n")
            self.partial[channel] = tail[:1024]
            for raw in lines:
                if not raw.startswith(b"Test Case "):
                    continue
                match = CASE.fullmatch(raw.rstrip(b"\r").decode(errors="replace"))
                if match:
                    case = "/".join(match.group(1, 2, 3))
                    if case in self.cases:
                        self.results[case] = match.group(4)
        if now - self.last_print < 20:
            return
        self.last_print = now
        minutes, seconds = divmod(int(now - self.start), 60)
        passed = {case for case, state in self.results.items() if state == "passed"}
        skipped = len(self.results) - len(passed)
        activity = ("尚未收到测试输出" if self.last_output is None else
                    f"距上次测试输出 {int(now - self.last_output)} 秒")
        print(f"iPad 测试已运行 {minutes} 分 {seconds:02d} 秒 · "
              f"单元通过 {len(passed - self.ui)}/{len(self.cases) - len(self.ui)} · "
              f"界面通过 {len(passed & self.ui)}/{len(self.ui)} · 跳过 {skipped} 项 · {activity}",
              flush=True)


def execute(commands, derived, free, report, *, cases, monitor=None):
    children = []
    start = time.monotonic()
    try:
        for label, command, log, env in commands:
            # A diagnostic can span writes. Sharing one file descriptor lets
            # such a write swallow a whole XCTest record in the other stream.
            errors = None if children else log.with_suffix(".stderr.log")
            with log.open("xb") as out, (errors.open("xb") if errors else nullcontext(subprocess.STDOUT)) as err:
                child = subprocess.Popen(command, stdout=out, stderr=err,
                                         env=env, start_new_session=True)
            children.append((label, child, [log, errors] if errors else [log]))
        pending = {p.pid for _, p, _ in children}
        # The first command runs XCTest. A concurrent device build has its own log.
        test_pid = children[0][1].pid
        progress = TestProgress(cases, start)
        offsets, alerted = {}, set()
        while pending:
            if monitor:
                monitor()
            for label, child, logs in children:
                if child.pid not in pending:
                    continue
                for log in logs:
                    if child.pid != test_pid and child.pid in alerted:
                        break
                    offset = offsets.get(log, 0)
                    # Retain the error detector's overlap, feed only new bytes to progress.
                    resume = max(0, offset - 256)
                    with log.open("rb") as messages:
                        messages.seek(resume)
                        data = messages.read()
                        offsets[log] = messages.tell()
                    if child.pid == test_pid:
                        progress.update(data[offset - resume:], time.monotonic(), log)
                    if child.pid not in alerted and (b": error:" in data or b"** TEST FAILED **" in data):
                        alerted.add(child.pid)
                        print(f"::error::{label} 报错，其他测试继续收集证据", flush=True)
                if child.poll() is not None:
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
        for label, _, logs in children:
            path = logs[0]
            # Preserve both streams in the original evidence file and in the
            # console. Validate the entire file, including duplicates in stderr.
            for diagnostic in logs[1:]:
                if diagnostic.stat().st_size:
                    with path.open("ab") as out, diagnostic.open("rb") as err:
                        out.write(b"\n--- xcodebuild stderr ---\n")
                        shutil.copyfileobj(err, out)
                diagnostic.unlink()
            with path.open(errors="replace") as log:
                for line in log:
                    if label != "设备编译" or "error:" in line or "Verified unsigned" in line:
                        print(line, end="")


def only(cases):
    return ["-only-testing:" + c for c in sorted(cases)] + ["-skip-testing:" + LIVE]


def stage(derived, result, common, log, selectors, cases, free, report, extra=(), monitor=None):
    require(cases, "empty XCTest stage")
    cmd = ["xcodebuild", "test-without-building", *common, "-parallel-testing-enabled", "NO",
           "-resultBundlePath", str(result), *selectors]
    commands = [(f"iPad（{len(cases)} 项）", cmd, log, None), *extra]
    status = execute(commands, derived, free, report, cases=cases, monitor=monitor)
    if status:
        return status, None
    summary = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)]))
    validate_log(log, summary, cases, report)
    return 0, summary


def combine(records, cases):
    seen = set()
    total = dict(result="Passed", passedTests=0, failedTests=0, skippedTests=0, totalTestCount=0,
                 expectedFailures=0)
    for group, summary in records:
        require(group and not seen.intersection(group) and summary["result"] == "Passed"
                and summary["totalTestCount"] == len(group) and summary["failedTests"] == 0
                and summary["expectedFailures"] == 0, "overlapping or incomplete stages")
        seen.update(group)
        for key in total.keys() - {"result"}:
            total[key] += summary[key]
    require(seen == cases and total["passedTests"] + total["skippedTests"] == len(cases),
            "incomplete XCTest coverage")
    return total


def run(derived, result, selectors, common, free, report, *, focused=False):
    import ui_priority
    import ui_split
    out = Path(result).parent
    if focused:
        require(selectors and all(s.startswith("-only-testing:" + UI) for s in selectors),
                "expected a fixed UI diagnostic")
        selectors = [*selectors, "-skip-testing:" + LIVE]
    full = not any(s.startswith("-only-testing:") for s in selectors)
    prior = promotion() if full else None
    if prior:
        report(f"核对通过，引用同树完整验证 {prior}，本次重跑核心及组件测试")
        selectors = only(sample())
    cases = selected_cases(selectors, inventory())
    paths = [] if focused or prior else ui_priority.indexes()
    first = ui_priority.select(cases, paths, report) if paths else set()
    split = full and not prior and os.environ.get("MILES_UI_SPLIT") == "true"
    peer, window = ui_split.schedule(cases - first, report) if split else (set(), None)
    local_logs, peer_lines = [], []
    overlap = (not focused and not prior and os.environ.get("MILES_DEVICE_CACHE")
               and os.environ.get("MILES_OVERLAP") == "true" and device_capacity(free(derived))
               and os.environ.get("GITHUB_EVENT_NAME") in ("pull_request", "push")
               and not os.environ.get("GITHUB_REF", "").startswith("refs/tags/"))
    extra = []
    if overlap:
        extra.append(("设备编译", ["/usr/bin/nice", "-n", "8", "bash", "ci/package.sh", "verify"],
                      out / "device.log", device_env()))
    records = []

    def local(group, bundle, log, flags, additional=(), monitor=None):
        status, summary = stage(derived, bundle, common, log, flags, group, free, report, additional, monitor)
        if status:
            ui_priority.remember(paths, [log])
        else:
            records.append((group, summary))
            local_logs.append(log)
        return status

    if first and first != cases:
        report(f"优先执行 {len(first)} 项界面测试，失败即保留结果并停止后续分组。")
        status = local(first, out / "Priority.xcresult", out / "priority.log", only(first))
        if status:
            return status
    else:
        first.clear()
    log = out / "lane-0.log"
    with ui_split.offer(derived, peer, report, window) as ticket:
        if ticket is None:
            peer.clear()
        remaining = cases - first - peer
        flags = [*selectors, *("-skip-testing:" + c for c in sorted(first | peer))]
        report(f"本次作业使用一台 iPad，设备编译{'并行' if overlap else '独立调度'}")
        monitor = (lambda: ui_split.check_peer(ticket)) if ticket else None
        status = local(remaining, result, log, flags, extra, monitor)
        if status:
            return status
        if ticket:
            remote = ui_split.collect(ticket, peer, log, report, peer_lines)
            if remote is None:
                status = local(peer, out / "Settings.xcresult", out / "settings.log", only(peer))
                if status:
                    return status
            else:
                records.append((peer, remote))
    summary = combine(records, cases)
    if full and not prior and paths:
        ui_split.record_times(local_logs, peer_lines, cases, report)
    if len(records) > 1:
        report(f"合计核对 {len(cases)} 项，实际通过 {summary['passedTests']} 项，跳过 {summary['skippedTests']} 项。")
    (out / "lane-0.json").write_text(json.dumps(summary))
    (out / "summary.json").write_text(json.dumps(summary))
    for path in paths:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            report("未能清除上次失败提示。")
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

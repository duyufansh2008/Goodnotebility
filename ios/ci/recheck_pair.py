"""Split only fixed offline UI diagnostics. The shell owns the first iPad."""
from contextlib import contextmanager
from datetime import datetime
import json
import os
import re
import signal
import subprocess
import time
import uuid

import recheck
from sim_products import validate_products


def groups(expected):
    if len(expected) < 2 or not all(case.startswith(recheck.UI + "/") for case in expected):
        raise ValueError("Need two or more UI cases")
    cases = sorted(expected)
    return set(cases[::2]), set(cases[1::2])


def capacity(free, report):
    system, storage = free
    if os.environ.get("MILES_SERIAL") == "true":
        report("已指定串行复测")
        return False
    try:
        values = subprocess.check_output(
            ["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize", "kern.memorystatus_vm_pressure_level"],
            text=True, timeout=5)
        cores, memory, pressure = map(int, values.split())
        load = os.getloadavg()[0]
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        report(f"无法确认双机资源（{type(error).__name__}）")
        return False
    report(f"双机探测为 {cores} 核、{memory // 2**30} GiB 内存、压力等级 {pressure}、"
           f"一分钟负载 {load:.1f}，系统卷余量 {system} GiB、CI 卷余量 {storage} GiB")
    limits = [(cores >= 8, "不足 8 核"), (memory >= 16 * 2**30, "内存不足 16 GiB"),
              (pressure == 1, "内存压力偏高"), (load <= cores, "负载高于物理核心数"),
              (system >= 30, "系统卷不足 30 GiB"), (storage >= 60, "CI 卷不足 60 GiB")]
    reasons = [reason for ok, reason in limits if not ok]
    if reasons:
        report("、".join(reasons))
    return not reasons


@contextmanager
def companion(primary, report):
    owned = None
    ready = False
    try:
        try:
            value = subprocess.check_output(
                ["xcrun", "simctl", "create", "Goodnotebility-Recheck-" + uuid.uuid4().hex,
                 os.environ["MILES_RECHECK_KIND"], "com.apple.CoreSimulator.SimRuntime.iOS-27-3"],
                text=True, timeout=45).strip()
            if str(uuid.UUID(value)) != value.lower() or value.lower() == primary.lower():
                raise ValueError("Invalid companion")
            owned = value
            start = time.monotonic()
            subprocess.run(["xcrun", "simctl", "bootstatus", owned, "-b"], check=True, timeout=150)
            report(f"第二台 iPad 就绪用时 {time.monotonic() - start:.1f} 秒")
            ready = True
        except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
            report(f"第二台 iPad 未就绪（{type(error).__name__}）")
        yield owned if ready else None
    finally:
        if owned:
            try:
                subprocess.run(["xcrun", "simctl", "shutdown", owned], timeout=40, check=False)
            finally:
                subprocess.run(["xcrun", "simctl", "delete", owned], timeout=45, check=True)
                report("已删除本次新建的第二台 iPad")


def execute(devices, plan, result, assigned, free, report):
    start = time.monotonic()
    second = result.parent / "second"
    second.mkdir()
    jobs = []
    try:
        for device, bundle, cases in zip(devices, (result, second / result.name), assigned, strict=True):
            args = ["xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination",
                    "platform=iOS Simulator,id=" + device, "-parallel-testing-enabled", "NO",
                    "-resultBundlePath", str(bundle), *["-only-testing:" + c for c in sorted(cases)]]
            path = bundle.parent / "lane.log"
            with path.open("xb") as log:
                child = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            jobs.append((child, path))
        pending = {0, 1}
        while pending:
            for i in sorted(pending):
                code = jobs[i][0].poll()
                if code is not None:
                    pending.remove(i)
                    report(f"iPad {i+1} 分配 {len(assigned[i])} 项，耗时 {time.monotonic()-start:.1f} 秒，退出码 {code}")
            system, storage = free()
            if system < 10 or storage < 8:
                raise RuntimeError("双机复测磁盘余量不足")
            if pending:
                time.sleep(1)
    finally:
        for child, path in jobs:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(child.pid, signal.SIGKILL)
                    child.wait()
                except ProcessLookupError:
                    pass
            with path.open(errors="replace") as log:
                for line in log:
                    print(line, end="")
    for child, _ in jobs:
        if child.returncode:
            return child.returncode
    with (second / "summary.json").open("x") as out:
        subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                        "--path", str(second / result.name)], stdout=out, check=True, timeout=60)
    return 0


def attempt(primary, derived, result, cached, free, report):
    def serial(reason):
        report(f"{reason}，本次用一台 iPad 复测全部所选用例，未验证并行")
        return None

    _, expected = recheck.selection(os.environ["RECHECK_SUITE"])
    if len(expected) < 2 or not capacity(free(derived), report):
        return serial("未满足双机条件")
    if cached is None:
        root = derived / "Build/Products"
        plans = list(root.glob("*.xctestrun"))
        if len(plans) != 1 or plans[0].is_symlink() or not plans[0].is_file():
            return serial(f"本次编译找到 {len(plans)} 份计划，无法确认唯一常规文件")
        cached = plans[0]
        validate_products(root, cached)
    def interrupt(*_):
        raise KeyboardInterrupt
    previous = signal.signal(signal.SIGTERM, interrupt)
    try:
        with companion(primary, report) as other:
            if not other:
                return serial("第二台设备不可用")
            report("两台临时 iPad 共用本次核验的一个测试包，各自执行独立用例")
            return execute((primary, other), cached, result, groups(expected), lambda: free(derived), report)
    finally:
        signal.signal(signal.SIGTERM, previous)


def interval(path):
    # XCTest timestamps are from the same host. Process overlap alone is insufficient.
    pattern = re.compile(r"Test Suite 'MilesWriteUITests\.xctest' (started|passed) at (.+)\.")
    with path.open(errors="replace") as log:
        times = [m.groups() for line in log if (m := pattern.fullmatch(line.strip()))]
    if [state for state, _ in times] != ["started", "passed"]:
        raise ValueError("Cannot confirm UI execution times")
    return tuple(datetime.fromisoformat(stamp) for _, stamp in times)


def verify_pair(out, expected):
    times = []
    for folder, cases in zip((out, out / "second"), groups(expected), strict=True):
        recheck.verify(folder, cases, "lane.log")
        data = json.loads((folder / "summary.json").read_text())
        if data["totalTestCount"] != len(cases) or data["expectedFailures"] != 0:
            raise ValueError("Unexpected result count")
        times.append(interval(folder / "lane.log"))
    overlap = (min(t[1] for t in times) - max(t[0] for t in times)).total_seconds()
    from cached_xcodebuild import report
    report(f"双机复测通过 {len(expected)} 项，两组界面测试实际重叠 {max(0, overlap):.1f} 秒")
    if overlap <= 0 and os.environ.get("RECHECK_SUITE") == "pair":
        raise ValueError("No overlap between the two UI suites")

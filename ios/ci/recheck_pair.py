"""Split offline UI cases inside one job. The shell owns the first iPad."""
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


LIVE_SKIP = "-skip-testing:MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"
WIDGET = "MilesWriteTests/SettingsTests/testRecentWidgetReusesOnlyUnchangedProtectedPublication"


def groups(expected, history=None):
    ui = {case for case in expected if case.startswith(recheck.UI + "/")}
    if len(ui) < 2:
        raise ValueError("Need two or more UI cases")
    durations = history or {}
    left, right = set(expected) - ui, set()
    cost = [25 if left else 0, 0]
    ordered = sorted(ui, key=lambda c: (-durations.get(c, 30), c))
    for case in ordered:
        lane = int(cost[0] > cost[1])
        if case == ordered[-1] and len(right) == len(ui) - 1:
            lane = 0
        (left, right)[lane].add(case)
        cost[lane] += durations.get(case, 30)
    return left, right


def requested(selectors):
    if selectors is None:
        return recheck.selection(os.environ["RECHECK_SUITE"])[1]
    if [s for s in selectors if not s.startswith("-only-testing:")] != [LIVE_SKIP]:
        raise ValueError("Unrecognized offline selection")
    return recheck.expand([s.removeprefix("-only-testing:") for s in selectors if s != LIVE_SKIP])


def first_filters(selectors, assigned):
    first, second = assigned
    if selectors is None:
        return ["-only-testing:" + case for case in sorted(first)]
    if list(selectors) == [LIVE_SKIP]:
        # Retain dynamic discovery in a full run. Extra methods fail the inventory check.
        return [LIVE_SKIP, *["-skip-testing:" + case for case in sorted(second)]]
    unit = [s for s in selectors if s.startswith("-only-testing:" + recheck.UNIT + "/")]
    return [*unit, LIVE_SKIP, *["-only-testing:" + c for c in sorted(first) if c.startswith(recheck.UI + "/")]]


def history(path):
    try:
        if path.is_symlink() or path.stat().st_size > 65536:
            return {}
        return {k: v for k, v in json.loads(path.read_text()).items() if type(v) in (int, float) and 0 < v <= 600}
    except (OSError, ValueError, AttributeError):
        return {}


def idle_cpu():
    # The first line covers time since boot. Use only the next one-second sample.
    raw = subprocess.check_output(["/usr/bin/top", "-l", "2", "-s", "1", "-n", "0"],
                                  env=dict(os.environ, LC_ALL="C"), text=True, timeout=6)
    values = re.findall(r"^CPU usage:.*?([0-9.]+)% idle", raw, re.MULTILINE)
    if len(values) != 2 or not 0 <= float(values[-1]) <= 100:
        raise ValueError("No current CPU sample")
    return float(values[-1])


def memory_sample():
    raw = subprocess.check_output(["/usr/bin/vm_stat"], env=dict(os.environ, LC_ALL="C"), text=True, timeout=5)
    size = re.search(r"page size of (\d+) bytes", raw)
    if not size or int(size[1]) not in (4096, 16384):
        raise ValueError("Unknown VM page size")
    pages = {key: int(count) * int(size[1]) for key, count in
             re.findall(r"^([^:\n]+):\s*(\d+)\.?\s*$", raw, re.MULTILINE)}
    # File-backed pages are an indicator of cache size, not guaranteed free RAM.
    return pages["Pages free"] + pages["File-backed pages"], pages["Swapouts"]


def pressure_level():
    return int(subprocess.check_output(
        ["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"], text=True, timeout=5))


def capacity(free, report, *, settle=0):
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
              (system >= 30, "系统卷不足 30 GiB"), (storage >= 60, "CI 卷不足 60 GiB")]
    reasons = [reason for ok, reason in limits if not ok]
    if reasons:
        report("、".join(reasons))
        return False
    if pressure == 1 and load <= cores:
        return True
    if not settle or pressure not in (1, 2):
        report("内存压力或负载偏高")
        return False
    # A cold compilation distorts the one-minute load average. At warning
    # level require two quiet intervals and keep watching swap during XCTest.
    deadline = time.monotonic() + settle
    report(f"编译结束后重新采样，最多等待 {settle} 秒")
    try:
        _, previous = memory_sample()
        stable = 0
        while time.monotonic() < deadline:
            time.sleep(3)
            idle = idle_cpu()
            pressure = pressure_level()
            cache, swapped = memory_sample()
            delta = swapped - previous
            previous = swapped
            report(f"压力等级 {pressure}，CPU 空闲 {idle:.1f}%，空闲页与文件页合计 {cache // 2**20} MiB，"
                   f"本次采样换出 {delta / 2**20:.1f} MiB")
            if pressure == 1 and idle >= 50:
                return True
            quiet = pressure == 2 and idle >= 65 and cache >= 1536 * 2**20 and 0 <= delta <= 4 * 2**20
            stable = stable + 1 if quiet else 0
            if stable == 2:
                return True
            if pressure not in (1, 2):
                break
    except (OSError, KeyError, ValueError, subprocess.SubprocessError) as error:
        report(f"无法确认当前负载（{type(error).__name__}）")
    return False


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


def execute(devices, plan, result, assigned, free, report, selectors=None):
    start = time.monotonic()
    minimum = free()
    second = result.parent / "second"
    second.mkdir()
    jobs = []
    _, swapped = memory_sample()
    sample_at = start + 5
    try:
        filters = (first_filters(selectors, assigned), ["-only-testing:" + c for c in sorted(assigned[1])])
        for device, bundle, flags in zip(devices, (result, second / result.name), filters, strict=True):
            args = ["xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination",
                    "platform=iOS Simulator,id=" + device, "-parallel-testing-enabled", "NO",
                    "-resultBundlePath", str(bundle), *flags]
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
            minimum = min(minimum[0], system), min(minimum[1], storage)
            if system < 10 or storage < 8:
                raise RuntimeError("双机复测磁盘余量不足")
            if pending and time.monotonic() >= sample_at:
                _, current = memory_sample()
                if pressure_level() not in (1, 2) or current - swapped >= 256 * 2**20:
                    raise RuntimeError("内存压力过高或换出量骤增，停止本次双机任务")
                swapped = current
                sample_at = time.monotonic() + 5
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
    report(f"双机测试用时 {time.monotonic()-start:.1f} 秒，最低余量为系统卷 {minimum[0]} GiB、CI 卷 {minimum[1]} GiB")
    for child, _ in jobs:
        if child.returncode:
            return child.returncode
    for folder in (result.parent, second):
        with (folder / "summary.json").open("x") as out:
            subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                            "--path", str(folder / result.name)], stdout=out, check=True, timeout=60)
    return 0


def attempt(primary, derived, result, cached, free, report, selectors=None):
    def serial(reason):
        report(f"{reason}，本次用一台 iPad 复测全部所选用例，未验证并行")
        return None

    expected = requested(selectors)
    if sum(c.startswith(recheck.UI + "/") for c in expected) < 2:
        return serial("界面用例少于两项")
    probe = selectors is None and os.environ.get("RECHECK_SUITE") == "pair"
    if not capacity(free(derived), report, settle=24 if probe else 10):
        return serial("未满足双机条件")
    system, storage = free(derived)
    if system < 30 or storage < 60:
        return serial("等待期间磁盘余量下降")
    if cached is None:
        root = derived / "Build/Products"
        plans = list(root.glob("*.xctestrun"))
        if len(plans) != 1 or plans[0].is_symlink() or not plans[0].is_file():
            return serial(f"本次编译找到 {len(plans)} 份计划，无法确认唯一常规文件")
        cached = plans[0]
        try:
            validate_products(root, cached)
        except (OSError, ValueError, KeyError) as error:
            return serial(f"不能共享本次测试计划（{type(error).__name__}）")

    def interrupt(*_):
        raise KeyboardInterrupt
    previous = signal.signal(signal.SIGTERM, interrupt)
    try:
        with companion(primary, report) as other:
            if not other:
                return serial("第二台设备不可用")
            if pressure_level() not in (1, 2):
                return serial("第二台启动后内存压力过高")
            report("两台临时 iPad 共用本次核验的一个测试包，各自执行独立用例")
            path = derived.parent / "ui-seconds.json"
            durations = history(path)
            assigned = groups(expected, durations)
            status = execute((primary, other), cached, result, assigned, lambda: free(derived), report, selectors)
            if status:
                return status
            durations.update(verify_pair(result.parent, assigned, normal=selectors is not None))
            tmp = path.with_suffix(".tmp-" + uuid.uuid4().hex)
            try:
                tmp.write_text(json.dumps(durations))
                tmp.replace(path)
            except OSError:
                report("无法保存耗时，后续沿用上次分组依据")
            return 0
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


def verify_pair(out, assigned, normal=False):
    times, summaries, durations = [], [], {}
    for folder, cases in zip((out, out / "second"), assigned, strict=True):
        durations.update(recheck.verify(folder, cases, "lane.log", WIDGET if normal else None))
        data = json.loads((folder / "summary.json").read_text())
        if data["totalTestCount"] != len(cases) or data["expectedFailures"] != 0:
            raise ValueError("Unexpected result count")
        summaries.append(data)
        times.append(interval(folder / "lane.log"))
    overlap = (min(t[1] for t in times) - max(t[0] for t in times)).total_seconds()
    from cached_xcodebuild import report
    counts = {key: sum(row[key] for row in summaries) for key in
              ("totalTestCount", "passedTests", "skippedTests", "failedTests", "expectedFailures")}
    report(f"双机通过 {counts['passedTests']} 项，跳过 {counts['skippedTests']} 项，"
           f"两组界面测试实际重叠 {max(0, overlap):.1f} 秒")
    if overlap <= 0 and os.environ.get("RECHECK_SUITE") == "pair":
        raise ValueError("No overlap between the two UI suites")
    (out / "summary.json").rename(out / "first.json")
    (out / "summary.json").write_text(json.dumps(dict(result="Passed", **counts)))
    return durations

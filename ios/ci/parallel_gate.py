"""One owner of the Xcode slot. Read one build, never write the same result twice."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import time
import uuid

import recheck_pair
from offline_gate import LIVE, inventory, promotion, require, sample, validate

GIB = 1024**3
UI = "MilesWriteUITests/"


def resources(cores, memory, system, storage, pressure, load):
    if pressure != 1 or cores < 6 or memory < 16 or system < 28 or storage < 48 or load > cores * .85:
        return 1, False
    dual = system >= 32 and storage >= 60 and cores >= 8
    # A third process (device compiler) needs extra memory alongside two iPads.
    return (2 if dual else 1), (not dual or memory >= 24)


def capacity(free, report, *, settle=0):
    if os.environ.get("MILES_SERIAL") == "true":
        report("已指定串行运行")
        return 1, False
    try:
        values = subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize",
                                          "kern.memorystatus_vm_pressure_level"], text=True, timeout=5)
        cores, memory, pressure = map(int, values.split())
        load = os.getloadavg()[0]
        report(f"双机探测为 {cores} 核、{memory // GIB} GiB 内存、压力等级 {pressure}、"
               f"一分钟负载 {load:.1f}，系统卷余量 {free[0]} GiB、CI 卷余量 {free[1]} GiB")
        slots, concurrent = resources(cores, memory // GIB, *free, pressure, load)
        if slots == 1 and settle and pressure in (1, 2):
            eligible, _ = resources(cores, memory // GIB, *free, 1, 0)
            if eligible == 2 and recheck_pair.recovered(report, settle):
                return 2, False  # No simultaneous device compiler after a pressure warning.
        return slots, concurrent
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        report(f"无法确认当前负载（{type(error).__name__}），保留串行")
        return 1, False


def balance(cases, timings, *, has_units=True):
    # Reserve time on the primary only when it also runs the unit bundle.
    weights = [25 if has_units else 0, 0]
    remote = set()
    for case in sorted(cases, key=lambda c: (-timings.get(c, 30), c)):
        index = int(weights[1] < weights[0] and len(remote) < len(cases) - 1)
        weights[index] += timings.get(case, 30)
        if index:
            remote.add(case)
    return remote


def timings_file(derived):
    return derived.parent / "ui-seconds.json"


def timings(derived):
    try:
        rows = json.loads(timings_file(derived).read_text())
        return {k: v for k, v in rows.items() if type(v) in (int, float) and 0 < v <= 600}
    except (OSError, ValueError, AttributeError):
        return {}


def save_times(derived, logs):
    rows = timings(derived)
    for path in logs:
        with path.open(errors="replace") as log:
            for line in log:
                match = re.fullmatch(r"Test Case '-\[(MilesWriteUITests)\.(\w+) (test\w+)\]' passed \((\d+(?:\.\d+)?) seconds?\)\.", line.strip())
                if match:
                    rows["/".join(match.groups()[:3])] = float(match[4])
    tmp = timings_file(derived).with_suffix(".tmp-" + uuid.uuid4().hex)
    try:
        tmp.write_text(json.dumps(rows))
        tmp.replace(timings_file(derived))
    except OSError:
        print("本次未能保存耗时，下一次沿用默认分组。")


def partition_cases(selectors, available, history):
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
    ui = {c for c in expected if c.startswith(UI)}
    second = balance(ui, history, has_units=bool(expected - ui)) if len(ui) >= 2 else set()
    # Preserve discovery on the primary device for the full suite. Changed lanes
    # use explicit UI methods so nested skips cannot be ignored by XCTest.
    if only:
        primary = [s for s in selectors if not s.startswith("-only-testing:" + UI)]
        primary += ["-only-testing:" + c for c in sorted(ui - second)]
    else:
        primary = list(selectors) + ["-skip-testing:" + c for c in sorted(second)]
    return (primary, expected - second), (["-only-testing:" + c for c in sorted(second)], second)


@contextmanager
def extra_ipad(primary, enabled, report):
    owned = None
    ready = False
    def cleanup():
        nonlocal owned
        device, owned = owned, None
        try:
            subprocess.run(["xcrun", "simctl", "shutdown", device], timeout=45, check=False)
        finally:
            subprocess.run(["xcrun", "simctl", "delete", device], timeout=45, check=True)
            report("已删除本次新建的第二台 iPad")

    try:
        if enabled:
            try:
                name = "Goodnotebility-UI-" + uuid.uuid4().hex
                value = subprocess.check_output(["xcrun", "simctl", "create", name,
                    os.environ["MILES_IPAD_KIND"], "com.apple.CoreSimulator.SimRuntime.iOS-27-3"],
                    text=True, timeout=60).strip()
                require(str(uuid.UUID(value)) == value.lower() and value.lower() != primary.lower(),
                        "invalid second simulator")
                owned = value
                start = time.monotonic()
                subprocess.run(["xcrun", "simctl", "bootstatus", owned, "-b"], check=True, timeout=150)
                report(f"第二台 iPad 就绪用时 {time.monotonic() - start:.1f} 秒")
                ready = recheck_pair.pressure_level() == 1
                if not ready:
                    report("第二台启动后内存压力升高，执行测试前退回单机")
            except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
                report(f"第二台临时设备准备失败（{type(error).__name__}），保留全部用例串行执行")
        if owned and not ready:
            cleanup()
        yield owned if ready else None
    finally:
        if owned:
            cleanup()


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


def execute(commands, derived, free, report, *, dual=False):
    children = []
    start = time.monotonic()
    if dual:
        _, swapped = recheck_pair.memory_sample()
        sample_at = start + 5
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
            if dual and pending and time.monotonic() >= sample_at:
                _, current = recheck_pair.memory_sample()
                pressure = recheck_pair.pressure_level()
                require(pressure in (1, 2) and current - swapped < 256 * 2**20,
                        f"压力等级 {pressure}，本次换出量 {(current - swapped) / 2**20:.1f} MiB，停止双机任务")
                swapped, sample_at = current, time.monotonic() + 5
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


def run(device, derived, result, selectors, common, free, report, *, focused=False, plan=None):
    out = Path(result).parent
    probe = focused and os.environ.get("RECHECK_SUITE") == "pair"
    if focused:
        require(selectors and all(s.startswith("-only-testing:" + UI) for s in selectors),
                "expected a fixed UI diagnostic")
        selectors = [*selectors, "-skip-testing:" + LIVE]
    full = not any(s.startswith("-only-testing:") for s in selectors)
    prior = promotion() if full else None
    if prior:
        report(f"核对通过，引用同树完整验证 {prior}，本次重跑核心及组件测试")
        selectors = ["-only-testing:" + c for c in sorted(sample())] + ["-skip-testing:" + LIVE]
    available = inventory()
    first, second = partition_cases(selectors, available, timings(derived))
    slots, concurrent = capacity(free(derived), report, settle=(24 if probe else 10) if second[1] else 0)
    if slots == 2 and not second[1]:
        concurrent = True
    plans = [plan] if plan is not None else list((derived / "Build/Products").glob("*.xctestrun"))
    system, storage = free(derived)
    can_split = (slots == 2 and second[1] and system >= 32 and storage >= 60
                 and len(plans) == 1 and plans[0].is_file() and not plans[0].is_symlink())
    if second[1] and not can_split:
        report(f"未满足双机条件，保留全部所选用例。可用设备数 {slots}，测试计划数 {len(plans)}，"
               f"系统卷余量 {system} GiB、CI 卷余量 {storage} GiB")
    with extra_ipad(device, can_split, report) as other:
        lanes = [(device, first, Path(result)), (other, second, out / "Second.xcresult")] if other else [
            (device, (selectors, first[1] | second[1]), Path(result))]
        commands = []
        for i, (udid, (filters, cases), bundle) in enumerate(lanes):
            args = ["-xctestrun", str(plans[0]), "-destination", "platform=iOS Simulator,id=" + udid] if other else common
            cmd = ["xcodebuild", "test-without-building", *args, "-parallel-testing-enabled", "NO",
                   "-resultBundlePath", str(bundle), *filters]
            commands.append((f"iPad {i+1}（{len(cases)} 项）", cmd, out / f"lane-{i}.log", None))
        overlap = (not focused and not prior and concurrent and os.environ.get("MILES_DEVICE_CACHE")
                   and os.environ.get("MILES_OVERLAP") == "true" and
                   os.environ.get("GITHUB_EVENT_NAME") in ("pull_request", "push") and
                   not os.environ.get("GITHUB_REF", "").startswith("refs/tags/"))
        if overlap:
            commands.append(("设备编译", ["/usr/bin/nice", "-n", "8", "bash", "ci/package.sh", "verify"],
                             out / "device.log", device_env()))
        report(f"本次使用 {len(lanes)} 台独立 iPad，设备编译{'并行' if overlap else '独立调度'}")
        status = execute(commands, derived, free, report, dual=bool(other))
        if status:
            return status
        summaries = []
        for i, (_, (_, cases), bundle) in enumerate(lanes):
            summary = json.loads(subprocess.check_output(
                ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)]))
            (out / f"lane-{i}.json").write_text(json.dumps(summary))
            with commands[i][2].open(errors="replace") as lines:
                skipped = validate(summary, lines, cases)
                report(f"iPad {i + 1} 核对 {len(cases)} 项，通过 {summary['passedTests']} 项，跳过 {len(skipped)} 项")
                for case in skipped:
                    report(f"独立文件保护探测未通过，跳过 {case}")
            summaries.append(summary)
        aggregate = {k: sum(row[k] for row in summaries) for k in
                     ("totalTestCount", "passedTests", "skippedTests", "failedTests", "expectedFailures")}
        (out / "summary.json").write_text(json.dumps(dict(result="Passed", **aggregate)))
        if other:
            recheck_pair.check_overlap([cmd[2] for cmd in commands[:2]], report, required=probe)
        save_times(derived, [cmd[2] for cmd in commands[:len(lanes)]])
        if prior:
            (out / "reused-run").write_text(str(prior))
        if overlap:
            with open(os.environ["GITHUB_OUTPUT"], "a") as outputs:
                print("device_verified=" + os.environ["GITHUB_SHA"], file=outputs)
    return 0

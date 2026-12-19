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

from offline_gate import LIVE, inventory, promotion, require, sample, validate

GIB = 1024**3
UI = "MilesWriteUITests/"


def resources(cores, memory, system, storage, pressure, load):
    if pressure != 1 or cores < 6 or memory < 16 or system < 28 or storage < 48 or load > cores * .85:
        return 1, False
    dual = system >= 32 and storage >= 60 and cores >= 8
    # A third process (device compiler) needs extra memory alongside two iPads.
    return (2 if dual else 1), (not dual or memory >= 24)


def capacity(free):
    try:
        values = subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize",
                                          "kern.memorystatus_vm_pressure_level"], text=True, timeout=5)
        cores, memory, pressure = map(int, values.split())
        return resources(cores, memory // GIB, *free, pressure, os.getloadavg()[0])
    except (OSError, ValueError, subprocess.SubprocessError):
        return 1, False


def balance(cases, timings):
    # Give the primary device a head start cost for launching and running the unit bundle.
    weights = [25, 0]
    remote = set()
    for case in sorted(cases, key=lambda c: (-timings.get(c, 30), c)):
        index = int(weights[1] < weights[0])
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
    second = balance(ui, history) if len(ui) >= 2 else set()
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
                subprocess.run(["xcrun", "simctl", "bootstatus", owned, "-b"], check=True, timeout=150)
                ready = True
            except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
                report(f"第二台临时设备准备失败（{type(error).__name__}），保留全部用例串行执行")
        yield owned if ready else None
    finally:
        if owned:
            subprocess.run(["xcrun", "simctl", "shutdown", owned], timeout=45, check=False)
            subprocess.run(["xcrun", "simctl", "delete", owned], timeout=45, check=True)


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


def run(device, derived, result, selectors, common, free, report):
    out = Path(result).parent
    full = not any(s.startswith("-only-testing:") for s in selectors)
    prior = promotion() if full else None
    if prior:
        report(f"核对通过，引用同树完整验证 {prior}，本次重跑核心及组件测试")
        selectors = ["-only-testing:" + c for c in sorted(sample())] + ["-skip-testing:" + LIVE]
    available = inventory()
    first, second = partition_cases(selectors, available, timings(derived))
    slots, concurrent = capacity(free(derived))
    if slots == 2 and not second[1]:
        concurrent = True
    plans = list((derived / "Build/Products").glob("*.xctestrun"))
    can_split = slots == 2 and second[1] and len(plans) == 1 and not plans[0].is_symlink()
    with extra_ipad(device, can_split, report) as other:
        lanes = [(device, first, Path(result)), (other, second, out / "Second.xcresult")] if other else [
            (device, (selectors, first[1] | second[1]), Path(result))]
        commands = []
        for i, (udid, (filters, cases), bundle) in enumerate(lanes):
            args = ["-xctestrun", str(plans[0]), "-destination", "platform=iOS Simulator,id=" + udid] if other else common
            cmd = ["xcodebuild", "test-without-building", *args, "-parallel-testing-enabled", "NO",
                   "-resultBundlePath", str(bundle), *filters]
            commands.append((f"iPad {i+1}（{len(cases)} 项）", cmd, out / f"lane-{i}.log", None))
        overlap = (not prior and concurrent and os.environ.get("MILES_DEVICE_CACHE")
                   and os.environ.get("MILES_OVERLAP") == "true" and
                   os.environ.get("GITHUB_EVENT_NAME") in ("pull_request", "push") and
                   not os.environ.get("GITHUB_REF", "").startswith("refs/tags/"))
        if overlap:
            commands.append(("设备编译", ["/usr/bin/nice", "-n", "8", "bash", "ci/package.sh", "verify"],
                             out / "device.log", device_env()))
        report(f"本次使用 {len(lanes)} 台独立 iPad，设备编译{'并行' if overlap else '独立调度'}")
        status = execute(commands, derived, free, report)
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
        save_times(derived, [cmd[2] for cmd in commands[:len(lanes)]])
        if prior:
            (out / "reused-run").write_text(str(prior))
        if overlap:
            with open(os.environ["GITHUB_OUTPUT"], "a") as outputs:
                print("device_verified=" + os.environ["GITHUB_SHA"], file=outputs)
    return 0

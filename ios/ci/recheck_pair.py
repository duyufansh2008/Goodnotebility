"""Inspect this Mac's post-build load and verify overlap using XCTest's own timestamps."""
from datetime import datetime
import os
import re
import subprocess
import time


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


def recovered(report, settle):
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


def interval(path):
    # XCTest timestamps are from the same host. Process overlap alone is insufficient.
    pattern = re.compile(r"Test Suite 'MilesWriteUITests\.xctest' (started|passed) at (.+)\.")
    with path.open(errors="replace") as log:
        times = [m.groups() for line in log if (m := pattern.fullmatch(line.strip()))]
    if [state for state, _ in times] != ["started", "passed"]:
        raise ValueError("Cannot confirm UI execution times")
    return tuple(datetime.fromisoformat(stamp) for _, stamp in times)


def check_overlap(logs, report, *, required):
    times = [interval(path) for path in logs]
    overlap = (min(t[1] for t in times) - max(t[0] for t in times)).total_seconds()
    report(f"两组界面测试实际重叠 {max(0, overlap):.1f} 秒")
    if overlap <= 0 and required:
        raise ValueError("双机自检没有观测到界面测试同时执行")

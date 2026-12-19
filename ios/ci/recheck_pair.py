"""Inspect this Mac's post-build load and verify overlap using XCTest's own timestamps."""
from datetime import datetime
import os
import re
import subprocess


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


def interval(path):
    # XCTest timestamps are from the same host. Process overlap alone is insufficient.
    pattern = re.compile(r"Test Suite 'MilesWriteUITests\.xctest' (started|passed) at (.+)\.")
    with path.open(errors="replace") as log:
        times = [m.groups() for line in log if (m := pattern.fullmatch(line.strip()))]
    if [state for state, _ in times] != ["started", "passed"]:
        raise ValueError("Cannot confirm UI execution times")
    return tuple(datetime.fromisoformat(stamp) for _, stamp in times)

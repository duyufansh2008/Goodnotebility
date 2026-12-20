"""Admit independent single-iPad jobs on one Mac. No process or device discovery by PID."""
import fcntl
import json
import re
import threading
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import time

import recheck_pair as sensors
from cached_xcodebuild import report, GIB

ROOT = Path("/Volumes/CI-Storage/Goodnotebility-Simulator-Slots")
MIN_MEMORY = 2 * GIB


def lock_file(root, name):
    if (not root.is_dir() or root.resolve() != root or root.stat().st_uid != os.getuid()
            or stat.S_IMODE(root.stat().st_mode) != 0o700):
        raise RuntimeError("invalid simulator coordination directory")
    fd = os.open(root / name, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
        os.close(fd)
        raise RuntimeError("invalid simulator lock")
    return os.fdopen(fd, "r+b")


def take(file):
    try:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except BlockingIOError:
        return False


def release(file):
    fcntl.flock(file, fcntl.LOCK_UN)


def thermal_limit():
    try:
        raw = subprocess.check_output(["/usr/bin/pmset", "-g", "therm"], text=True, timeout=3)
        values = re.findall(r"CPU_Speed_Limit\s*=\s*(\d+)", raw)
        return int(values[-1]) if values else None
    except (OSError, subprocess.SubprocessError):
        return None


def observe(stop):
    """Sample next to the child, never hold the startup lock for reporting."""
    initial = None
    while not stop.is_set():
        try:
            available, swap = sensors.memory_sample()
            if initial is None:
                initial = swap
            sample = dict(at=time.time(), idle=sensors.idle_cpu(), available_mib=available // 2**20,
                          pressure=sensors.pressure_level(), cpu_limit=thermal_limit(),
                          swapout_mib=None if initial is None or swap is None else (swap-initial) // 2**20,
                          system_gib=shutil.disk_usage(Path.home()).free // GIB,
                          ci_gib=shutil.disk_usage(ROOT).free // GIB)
            print("native-sample " + json.dumps(sample), flush=True)
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            print(f"native-sample unavailable {type(error).__name__}", flush=True)
        stop.wait(19)


def can_join():
    try:
        idle = sensors.idle_cpu()
        available, _ = sensors.memory_sample()
        system = shutil.disk_usage(Path.home()).free // GIB
        storage = shutil.disk_usage(ROOT).free // GIB
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"并行资源采样失败（{type(error).__name__}），稍后重试", flush=True)
        return False
    allowed = system >= 10 and storage >= 30 and idle >= 20 and available >= MIN_MEMORY
    print(f"第二台 iPad {'放行' if allowed else '等待'}，系统盘 {system}/10 GiB，"
          f"CI 盘 {storage}/30 GiB，CPU 空闲 {idle}%/20%，"
          f"估算可用内存 {available // 2**20}/2048 MiB（实测值/最低值）", flush=True)
    return allowed


def stable(previous, current, pressure):
    return (pressure == 1 and current is not None and previous is not None
            and 0 <= current - previous < 256 * 2**20)


def admit(start, primary, *, parallel=True):
    # The primary owns only primary, even while booting and compiling.
    # The second job holds start until it exits or takes over primary.
    if not take(start):
        print("等待启动锁，已有并行任务或正在检查准入", flush=True)
        return None
    if take(primary):
        release(start)
        return "first"
    if not parallel:
        release(start)
        return None
    limit = thermal_limit()
    if limit is not None and limit < 100:
        print(f"等待系统解除热限速，CPU 上限 {limit}%", flush=True)
        release(start)
        return None
    if can_join():
        return "second"
    release(start)
    return None


def guard(previous):
    available, current = sensors.memory_sample()
    if available < MIN_MEMORY:
        burst = previous is not None and current is not None and current - previous >= 256 * 2**20
        if burst or sensors.pressure_level() not in (1, 2):
            raise RuntimeError(f"内存保护触发，可用内存 {available // 2**20} MiB，"
                               f"换出突增 {burst}，仅停止后启动的任务")
    return current


def supervise(role, start, primary, suite):
    extra = role == "second"
    env = dict(os.environ, MILES_GATE_HELD="1", MILES_EXTRA_JOB="1" if extra else "0")
    previous = None
    command = ["ci/package.sh", "verify"] if suite == "device" else ["ci/test.sh", suite]
    child = subprocess.Popen(["/bin/bash", *command], env=env, start_new_session=True)
    try:
        while extra:
            try:
                return child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            if take(primary):
                # Leave room for another eligible job as soon as the first exits.
                release(start)
                break
            previous = guard(previous)
        return child.wait()
    finally:
        if child.poll() is None:
            # Only signal this invocation. test.sh owns the UDID and its EXIT trap.
            try:
                os.killpg(child.pid, signal.SIGTERM)
                child.wait(timeout=45)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
            except ProcessLookupError:
                pass


def main(suite):
    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    with lock_file(ROOT, "admission") as start, lock_file(ROOT, "primary") as primary:
        began = time.monotonic()
        previous = None
        while True:
            try:
                _, current = sensors.memory_sample()
                pressure = sensors.pressure_level()
            except (OSError, ValueError, KeyError, subprocess.SubprocessError):
                pressure, current = None, None
            parallel = stable(previous, current, pressure)
            role = admit(start, primary, parallel=parallel)
            if role:
                break
            if not parallel:
                delta = None if previous is None or current is None else (current - previous) // 2**20
                print(f"等待主任务结束或内存恢复，压力 {pressure}，本轮换出 {delta} MiB", flush=True)
            previous = current
            time.sleep(6)
        lane = "未签名设备" if suite == "device" else "单台 iPad"
        report(f"{lane}，主机顺序 {role}，等待 {time.monotonic()-began:.1f} 秒")
        stop_sample = threading.Event()
        threading.Thread(target=observe, args=(stop_sample,), daemon=True).start()
        try:
            return supervise(role, start, primary, suite)
        finally:
            stop_sample.set()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))

"""Admit independent single-iPad jobs on one Mac. No process or device discovery by PID."""
import fcntl
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

import recheck_pair as sensors
from cached_xcodebuild import report, GIB

ROOT = Path("/Volumes/CI-Storage/Goodnotebility-Simulator-Slots")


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


def can_join():
    try:
        system = shutil.disk_usage(Path.home()).free // GIB
        storage = shutil.disk_usage(ROOT).free // GIB
        if system < 32 or storage < 60 or sensors.pressure_level() != 1:
            return False
        _, before = sensors.memory_sample()
        idle = sensors.idle_cpu()
        _, after = sensors.memory_sample()
        return idle >= 50 and 0 <= after - before <= 4 * 2**20 and sensors.pressure_level() == 1
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        return False


def admit(start, primary):
    # The first job holds both locks through build. During XCTest it releases
    # start. A second job must keep start until cleanup, even if primary exits.
    if not take(start):
        return None
    if take(primary):
        return "first"
    if can_join():
        return "second"
    release(start)
    return None


def guard(previous):
    _, current = sensors.memory_sample()
    pressure = sensors.pressure_level()
    if pressure not in (1, 2) or current - previous >= 256 * 2**20:
        raise RuntimeError(f"内存保护触发，压力等级 {pressure}，仅停止后启动的任务")
    return current


def supervise(role, start, primary, ready, suite):
    extra = role == "second"
    env = dict(os.environ, MILES_GATE_HELD="1", MILES_TEST_READY=str(ready),
               MILES_EXTRA_JOB="1" if extra else "0")
    previous = sensors.memory_sample()[1] if extra else None
    child = subprocess.Popen(["/bin/bash", "ci/test.sh", suite], env=env, start_new_session=True)
    try:
        while True:
            try:
                return child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            if role == "first" and ready.exists():
                release(start)
                role = "testing"
            if extra:
                if take(primary):
                    # The other job finished. Hold both locks until our own cleanup.
                    extra = False
                else:
                    previous = guard(previous)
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
        role = admit(start, primary)
        if not role:
            report("已有原生作业正在编译或当前资源不足，暂不创建第二台 iPad")
        while not role:
            time.sleep(6)
            role = admit(start, primary)
        report(f"本运行器仅启动一台 iPad，主机顺序 {role}，等待 {time.monotonic()-began:.1f} 秒")
        with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as tmp:
            return supervise(role, start, primary, Path(tmp) / "testing", suite)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))

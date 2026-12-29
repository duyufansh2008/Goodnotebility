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
MIN_MEMORY = GIB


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


def admission_busy(root):
    """A hint for the listener only. Never create a lock or grant a slot."""
    try:
        if root.resolve(strict=True) != root:
            return False
        directory = root.stat()
        if directory.st_uid != os.getuid() or stat.S_IMODE(directory.st_mode) != 0o700:
            return False
        fd = os.open(root / "admission", os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
                return False
            # The second native job holds this exclusive lock until it exits
            # or becomes primary. Drop our read probe immediately on close.
            try:
                fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
        finally:
            os.close(fd)
    except (OSError, RuntimeError):
        pass  # On uncertainty retain normal peer scheduling and admission.
    return False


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


def enough_memory():
    try:
        available, _ = sensors.memory_sample()
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"内存采样失败（{type(error).__name__}），稍后重试", flush=True)
        return False
    allowed = available >= MIN_MEMORY
    print(f"估算可用内存 {available // 2**20}/{MIN_MEMORY // 2**20} MiB（实测值/最低值），"
          f"内存检查{'通过' if allowed else '等待'}", flush=True)
    return allowed


def can_join():
    # CPU utilization is telemetry only. Thermal throttling is checked in admit().
    try:
        system = shutil.disk_usage(Path.home()).free // GIB
        storage = shutil.disk_usage(ROOT).free // GIB
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"并行资源采样失败（{type(error).__name__}），稍后重试", flush=True)
        return False
    allowed = enough_memory() and system >= 10 and storage >= 30
    print(f"第二份原生任务{'放行' if allowed else '等待'}，系统盘 {system}/10 GiB，"
          f"CI 盘 {storage}/30 GiB（实测值/最低值）", flush=True)
    return allowed


def admit(start, primary):
    # The primary owns only primary, even while booting and compiling.
    # The second job holds start until it exits or takes over primary.
    if not take(start):
        print("等待启动锁，已有并行任务或正在检查准入", flush=True)
        return None
    if take(primary):
        if enough_memory():
            release(start)
            return "first"
        release(primary)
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


def active_lanes():
    """A bounded scheduling hint. A partial listing is never an idle queue."""
    deadline = time.monotonic() + 12
    repo, current = os.environ["GITHUB_REPOSITORY"], int(os.environ["GITHUB_RUN_ID"])

    def page(path, key):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError
        data = json.loads(subprocess.check_output(
            ["gh", "api", f"repos/{repo}/actions/runs{path}per_page=100"],
            stderr=subprocess.DEVNULL, timeout=remaining))
        rows = data[key]
        if not isinstance(rows, list) or data["total_count"] != len(rows):
            raise ValueError
        return rows

    runs = set()
    for state in ("queued", "pending", "waiting", "in_progress"):
        for run in page(f"?status={state}&", "workflow_runs"):
            if run["id"] != current and run["path"].startswith((".github/workflows/ios", ".github/workflows/mac-storage", ".github/workflows/light-runners")):
                runs.add((int(run["id"]), int(run["run_attempt"])))
    if len(runs) > 6:
        raise ValueError
    lanes = set()
    for run, attempt in sorted(runs):
        for job in page(f"/{run}/attempts/{attempt}/jobs?", "jobs"):
            if job["status"] == "completed":
                continue
            labels = set(job["labels"])
            if not labels:
                raise ValueError
            if labels & {"miles-sim-1", "miles-ci", "miles-simulator"}:
                lanes.add(1)
            if labels & {"miles-sim-2", "miles-simulator"}:
                lanes.add(2)
    return lanes


def can_handoff():
    from ui_split import exchange, read_json

    offer = exchange() / "offer.json"
    if offer.resolve(strict=True) != offer or admission_busy(ROOT):
        return False
    # The producer's claim deadline already subtracts iPad startup time.
    until = read_json(offer).get("claim_until")
    return type(until) in (float, int) and 30 < until - time.monotonic() < 3600


def dispatch_hint(peer):
    try:
        busy = active_lanes()
        report("可见的占用或排队位置：" + (", ".join(map(str, sorted(busy))) or "无"))
        if peer:
            allowed = 1 not in busy and can_handoff()
        else:
            allowed = 2 not in busy
    except (KeyError, ValueError, TypeError, OSError, RuntimeError, AttributeError, subprocess.SubprocessError):
        report("无法取得完整队列或有效交接时限。")
        allowed = False
    if peer:
        report("可派发一号接手。" if allowed else "不派发接手作业，由二号补齐。")
        key = "available"
    else:
        report("配对验证原方案为共享，当前建议" + ("使用二号。" if allowed else "继续共享。"))
        key = "prefer_second"
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"{key}={str(allowed).lower()}", file=output)


def main(suite):
    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)
    if suite == "ui-peer":
        from ui_split import peer_expired
    with lock_file(ROOT, "admission") as start, lock_file(ROOT, "primary") as primary:
        began = time.monotonic()
        while True:
            if suite == "ui-peer" and peer_expired():
                return 0
            role = admit(start, primary)
            if role:
                break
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
    if sys.argv[1] in {"peer-dispatch", "pair-dispatch"}:
        dispatch_hint(sys.argv[1] == "peer-dispatch")
    else:
        sys.exit(main(sys.argv[1]))

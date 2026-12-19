"""Run verification on the persistent Mac. Reuse build inputs, never test results."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

GIB = 1024**3


def report(message):
    print(message, flush=True)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            print("- " + message, file=summary)


def package_key():
    # Project references, revisions and any committed transitive lock are inputs.
    return hashlib.sha256(subprocess.check_output([
        "git", "ls-tree", "-r", "HEAD", "--", "MilesWrite.xcodeproj", "NoteOCR/Package.swift",
        "Podfile", "Podfile.lock",
    ])).hexdigest()


def free_space(derived):
    return shutil.disk_usage(Path.home()).free // GIB, shutil.disk_usage(derived.parent).free // GIB


def compile_jobs(cores, ram, system, storage):
    # Do not raise the normal maximum without a comparison on this host.
    return 4 if cores <= 4 or ram < 16 or system < 16 or storage < 24 else 5


def watched(command, derived, phase, timeout=None):
    start = time.monotonic()
    system, storage = free_space(derived)
    if system < 10 or storage < 8:
        report(f"{phase} 未启动，系统卷余量 {system} GiB，CI 卷余量 {storage} GiB")
        return 1
    with subprocess.Popen(command) as child:
        while True:
            try:
                status = child.wait(timeout=10)
                break
            except subprocess.TimeoutExpired:
                free_system, free_storage = free_space(derived)
                system, storage = min(system, free_system), min(storage, free_storage)
                if system < 10 or storage < 8 or (timeout and time.monotonic() - start >= timeout):
                    print(f"::error::{phase} 超时或磁盘余量不足，停止当前命令。", flush=True)
                    child.terminate()
                    try:
                        child.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        child.kill()
                    status = 1
                    break
    report(f"{phase} 耗时 {time.monotonic() - start:.1f} 秒，退出码 {status}，"
           f"采样最低余量为系统卷 {system} GiB、CI 卷 {storage} GiB")
    return status


def run(args):
    derived = Path(args[args.index("-derivedDataPath") + 1]).resolve()
    stamp = derived / "verified-package-inputs"
    key = package_key()
    if (derived / "SourcePackages/workspace-state.json").is_file() and stamp.is_file() and stamp.read_text() == key:
        print("Reusing verified SwiftPM inputs", flush=True)
        args = [*args, "-skipPackageUpdates"]
    # A failed or interrupted resolution must never qualify the next build as warm.
    stamp.unlink(missing_ok=True)
    cores, memory = map(int, subprocess.check_output(
        ["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize"], text=True).split())
    jobs = compile_jobs(cores, memory // GIB, *free_space(derived))
    report(f"物理核心 {cores}，内存 {memory // GIB} GiB，Xcode 编译并发 {jobs}")
    phase = "模拟器编译" if "build-for-testing" in args else ("模拟器测试" if "test" in args else "设备编译")
    status = watched(["xcodebuild", *args, "-jobs", str(jobs), "-showBuildTimingSummary"], derived, phase)
    if status == 0:
        stamp.write_text(key)
    return status


def simulator(device, derived_path, result, *selectors):
    # test.sh has just created this destination and owns its cleanup. Request
    # boot once; let CoreSimulator finish setup during the incremental build.
    derived = Path(derived_path).resolve()
    common = ["-project", "MilesWrite.xcodeproj", "-scheme", "MilesWrite",
              "-destination", "platform=iOS Simulator,id=" + device,
              "-derivedDataPath", str(derived), "-configuration", "Debug"]
    if os.environ.get("MILES_PACKAGE_CACHE_PATH"):
        common.extend(["-packageCachePath", os.environ["MILES_PACKAGE_CACHE_PATH"]])
    status = watched(["xcrun", "simctl", "boot", device], derived, "启动临时 iPad", timeout=120)
    if status:
        return status
    status = run(["build-for-testing", *common])
    if status:
        return status
    status = watched(["xcrun", "simctl", "bootstatus", device], derived, "编译后等待 iPad 就绪", timeout=180)
    if status:
        return status
    # Same job, checkout, scheme, destination and DerivedData. Use the scheme
    # instead of picking a possibly stale .xctestrun by glob or timestamp.
    # Keep all selected groups in one session with one fresh result bundle.
    return watched(["xcodebuild", "test-without-building", *common, "-skipPackageUpdates",
                    "-parallel-testing-enabled", "NO", "-resultBundlePath", result, *selectors],
                   derived, "执行 XCTest")


if __name__ == "__main__":
    if sys.argv[1] == "--simulator":
        sys.exit(simulator(*sys.argv[2:]))
    sys.exit(run(sys.argv[1:]))

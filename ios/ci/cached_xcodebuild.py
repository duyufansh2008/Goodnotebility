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
    started = time.time()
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
    print(f"native-phase {phase} start={started:.3f} end={time.time():.3f} status={status}", flush=True)
    report(f"{phase} 耗时 {time.monotonic() - start:.1f} 秒，退出码 {status}，"
           f"采样最低余量为系统卷 {system} GiB、CI 卷 {storage} GiB")
    return status


def run(args):
    derived = Path(args[args.index("-derivedDataPath") + 1]).resolve()
    stamp = derived / "verified-package-inputs"
    key = package_key()
    if "-project" in args and args[args.index("-project") + 1] == "MilesWrite.xcodeproj":
        # The device workspace uses CocoaPods for GoogleSignIn and has a different graph.
        args = [*args, "-onlyUsePackageVersionsFromResolvedFile"]
    if not (derived / "SourcePackages/workspace-state.json").is_file():
        report("SwiftPM 缺少解析状态，按锁定版本准备依赖")
    elif not stamp.is_file() or stamp.read_text() != key:
        report("SwiftPM 缺少成功记录或输入已变化，重新核对依赖")
    else:
        report("Reusing verified SwiftPM inputs")
        args = [*args, "-skipPackageUpdates"]
    # A failed or interrupted resolution must never qualify the next build as warm.
    stamp.unlink(missing_ok=True)
    cores, memory = map(int, subprocess.check_output(
        ["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize"], text=True).split())
    jobs = compile_jobs(cores, memory // GIB, *free_space(derived))
    if os.environ.get("MILES_LOW_PRIORITY_DEVICE") == "1" or os.environ.get("MILES_EXTRA_JOB") == "1":
        jobs = min(jobs, 3)
    if os.environ.get("MILES_CAS") == "true" and "test" not in args and not any(
            flag.startswith("COMPILATION_CACHE_") for flag in args):
        from recheck_products import compilation_cache
        settings = compilation_cache(derived, *free_space(derived))
        if settings:
            args = [*args, *settings]
            report("使用本机编译缓存，命中情况见 Xcode 诊断")
    report(f"物理核心 {cores}，内存 {memory // GIB} GiB，Xcode 编译并发 {jobs}")
    phase = "模拟器编译" if "build-for-testing" in args else ("模拟器测试" if "test" in args else "设备编译")
    status = watched(["xcodebuild", *args, "-jobs", str(jobs), "-showBuildTimingSummary"], derived, phase)
    if status == 0:
        stamp.write_text(key)
    return status


def simulator(device, derived_path, result, *selectors, focused=False):
    import recheck_products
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
    plan = None
    if focused:
        try:
            plan = recheck_products.lookup(derived)
        except Exception as error:
            report(f"无法核验本机产物，重新编译（{type(error).__name__}）")
    if plan is None:
        (derived / recheck_products.INDEX).unlink(missing_ok=True)
        settings = []
        if focused:
            settings = recheck_products.compilation_cache(derived, *free_space(derived))
            report("专项复测使用本机 Xcode 编译缓存，实际命中见编译诊断" if settings else "专项复测使用常规增量编译")
        status = run(["build-for-testing", *common, *settings])
        if status:
            return status
        arguments = [*common, "-skipPackageUpdates"]
    else:
        report("专项复测已核对本次提交、依赖以及本机测试包，省去编译")
        arguments = ["-xctestrun", str(plan), "-destination", "platform=iOS Simulator,id=" + device]
    status = watched(["xcrun", "simctl", "bootstatus", device], derived, "编译后等待 iPad 就绪", timeout=180)
    if status:
        return status
    # The normal gate always uses this job's build. Diagnostics still require
    # a fresh device, test invocation and result bundle even on a cache hit.
    paired = focused and os.environ.get("RECHECK_SUITE") in {"pair", "writing", "settings", "shelf"}
    if paired or (not focused and os.environ.get("MILES_ADAPTIVE") == "true"):
        import signal
        import parallel_gate
        def interrupt(*_):
            raise KeyboardInterrupt
        signal.signal(signal.SIGTERM, interrupt)
        status = parallel_gate.run(derived, result, selectors, arguments, free_space, report, focused=focused)
    else:
        status = watched(["xcodebuild", "test-without-building", *arguments,
                          "-parallel-testing-enabled", "NO", "-resultBundlePath", result, *selectors],
                         derived, "执行 XCTest")
    if plan is None and (status == 65 or (focused and status == 0)):
        try:
            recheck_products.remember(derived)
        except Exception as error:
            report(f"无法登记专项复测产物（{type(error).__name__}），保留原测试结果")
    return status


if __name__ == "__main__":
    if sys.argv[1] in {"--simulator", "--focused"}:
        sys.exit(simulator(*sys.argv[2:], focused=sys.argv[1] == "--focused"))
    sys.exit(run(sys.argv[1:]))

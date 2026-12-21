"""Populate only the calling runner's regular dependency caches. Run from ios/."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

from cached_xcodebuild import free_space, package_key, report
from sim_products import LOCK, PROJECT, pins, require


def locations(root):
    # Same base directory as mac-cache.sh for automatic batches and low disk.
    yield "共用目录", root / "simulator/DerivedData"
    if root.parent.name == "review":
        for i in range(4):
            if free_space(root)[1] < 90:
                report("CI 卷不足 90 GiB，略过可选的分支预热")
                break
            yield f"分支目录 {i}", root / f"slot-{i}/simulator/DerivedData"


def download(command, **kwargs):
    # Only repeat a dependency fetch after a transport error. No build/test retries.
    for attempt in range(2):
        with tempfile.TemporaryFile() as log:
            try:
                result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=360, **kwargs)
            except subprocess.TimeoutExpired:
                log.seek(0)
                print(log.read().decode(errors="replace")[-2500:], flush=True)
                raise
            log.seek(0)
            output = log.read().decode(errors="replace")
        if result.returncode == 0:
            return
        if not attempt and re.search(r"timed? out|operation too slow|failed to connect|couldn't connect|"
                                     r"connection reset|could not resolve host|HTTP (502|503|504)", output, re.I):
            report("依赖下载出现网络错误，等待十秒后再取一次")
            time.sleep(10)
            continue
        print(output[-3500:], flush=True)
        result.check_returncode()


def verify(derived, lock, project):
    state = derived / "SourcePackages/workspace-state.json"
    require(state.is_file() and not state.is_symlink() and json.loads(state.read_text()), "missing SwiftPM state")
    graph = pins(lock)
    resolved = {p["identity"].lower(): p["state"]["revision"] for p in json.loads(lock.read_text())["pins"]}
    direct = re.findall(r'repositoryURL = "https://github.com/[^/]+/([^/"]+)\.git";\s*'
                        r'requirement = \{\s*kind = revision;\s*revision = ([0-9a-f]{40});',
                        project.read_text())
    require(direct and len(direct) == project.read_text().count("repositoryURL = "), "unexpected package graph")
    for name, revision in direct:
        require(resolved.get(name.lower()) == revision, f"wrong revision for {name}")
        checkout = derived / "SourcePackages/checkouts" / name
        require(checkout.is_dir() and not checkout.is_symlink(), f"missing checkout for {name}")
        actual = subprocess.check_output(["git", "-C", str(checkout), "rev-parse", "HEAD"], text=True).strip()
        require(actual == revision, f"wrong checkout for {name}")
    return graph, len(resolved), ", ".join(name for name, _ in direct)


def warm(root):
    key = package_key()
    graph = pins(LOCK) if LOCK.exists() else None
    for label, derived in locations(root):
        require(derived.resolve() == derived, "indirect DerivedData")
        derived.mkdir(mode=0o700, parents=True, exist_ok=True)
        require((derived / "SourcePackages").resolve() == derived / "SourcePackages", "indirect package directory")
        stamp = derived / "verified-package-inputs"
        require(not stamp.is_symlink(), "indirect cache marker")
        system, storage = free_space(derived)
        require(system >= 14 and storage >= 20, "low disk space")
        command = ["xcodebuild", "-resolvePackageDependencies", "-project", "MilesWrite.xcodeproj",
                   "-scheme", "MilesWrite", "-derivedDataPath", str(derived),
                   "-packageCachePath", os.environ["MILES_PACKAGE_CACHE_PATH"], "-skipPackageUpdates"]
        if os.environ.get("https_proxy", "").startswith("http://127.0.0.1:"):
            command.extend(["-scmProvider", "system"])
        if graph:
            command.append("-onlyUsePackageVersionsFromResolvedFile")
        stamp.unlink(missing_ok=True)
        report(f"{label} 开始准备 SwiftPM 依赖")
        download(command)
        current, count, names = verify(derived, LOCK, PROJECT / "project.pbxproj")
        require(graph is None or graph == current, "package graph changed")
        graph = current
        # The existing build driver reads this key only to skip remote updates.
        with stamp.open("x") as marker:
            marker.write(key)
        report(f"{label} 已解析 {count} 个远程包，核对直接依赖 {names}，依赖清单 {graph[:12]}")


def pods():
    # Populate CP_CACHE_DIR without replacing a device workspace or its lock.
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp)
        shutil.copytree(PROJECT, target / PROJECT.name, ignore=shutil.ignore_patterns("project.xcworkspace"))
        shutil.copyfile("Podfile", target / "Podfile")
        args = ["pod", "install"]
        if Path("Podfile.lock").is_file():
            shutil.copyfile("Podfile.lock", target / "Podfile.lock")
            args.append("--deployment")
        env = dict(os.environ, MILES_DEVICE_COPY="1", MILES_DEVICE_MODE="verify", COCOAPODS_DISABLE_STATS="true")
        download(args, cwd=target, env=env)
        lock = (target / "Podfile.lock").read_bytes()
        require(lock and lock == (target / "Pods/Manifest.lock").read_bytes(), "incomplete pod installation")
        report("CocoaPods 下载缓存已准备，安装清单一致")


def main():
    env = os.environ
    automatic = env["GITHUB_EVENT_NAME"] == "push" and env["GITHUB_REF"] == "refs/heads/main"
    require((automatic or env["GITHUB_EVENT_NAME"] == "workflow_dispatch") and env["RECHECK_SUITE"] in {
                "dependencies", "dependencies-1", "dependencies-2"}
            and env["GITHUB_SHA"] == subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
            "unexpected dependency job")
    scope = "main" if env["GITHUB_REF"] == "refs/heads/main" else "review"
    base = Path(env["RUNNER_TOOL_CACHE"]).resolve(strict=True) / "Goodnotebility/v1" / scope
    root = base / "Xcode-27C47"
    require(root.is_relative_to("/Volumes/CI-Storage") and root.resolve(strict=True) == root, "invalid cache root")
    for key, dest in [("MILES_PACKAGE_CACHE_PATH", root / "packages"),
                      ("CP_HOME_DIR", base / "cocoapods"), ("CP_CACHE_DIR", base / "pod-downloads")]:
        require(Path(env[key]).resolve() == dest, "unexpected cache location")
    report(f"只准备 {scope} 依赖，不构建、不启动模拟器、不产生测试结论")
    if automatic and free_space(root)[1] < 90:
        report("CI 卷不足 90 GiB，跳过自动预热，正常构建按需解析")
        return
    derived = root / "simulator/DerivedData"
    stamp = derived / "verified-package-inputs"
    if (automatic and stamp.is_file() and not stamp.is_symlink() and stamp.read_text() == package_key()
            and (derived / "SourcePackages/workspace-state.json").is_file()):
        report("本运行器已构建当前 SwiftPM 输入，跳过额外预热")
    else:
        warm(root)
    manifest = root / "device/device/Pods/Manifest.lock"
    if (automatic and manifest.is_file() and Path("Podfile.lock").is_file()
            and manifest.read_bytes() == Path("Podfile.lock").read_bytes()):
        report("当前设备工作区已安装锁定的 CocoaPods 版本")
    else:
        report("开始准备 CocoaPods 下载缓存")
        pods()


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""One-time Apple source/module probe. No simulator process, app link or packaging."""
from collections import Counter
from pathlib import Path, PurePosixPath
import hashlib
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from zipfile import ZipFile

PINS = {
    "SwiftMath": ("https://github.com/mgriebling/SwiftMath.git", "cd11ac420d1f064cea4b76378c82a9733d830da0"),
    "ZIPFoundation": ("https://github.com/weichsel/ZIPFoundation.git", "e7048f0569f0ba37df26f8357f560b9d25e9a284"),
    "SherpaOnnx": ("https://github.com/k2-fsa/sherpa-onnx.git", "4d40f91e0ddedf4bc7937aee5a2ca5862785a745"),
}
# Checksums from the exact project-pinned sherpa v2.0.4 / ONNX v1.28.2 manifests.
BIN = {
    "sherpa": ("https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-static.xcframework.zip", "4a4e58ea56acfb240003cb2fcf15c88117b3afbc75e779ab7fa12c7a005c8979"),
    "onnx": ("https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.1/onnxruntime-ios-static-xcframework-1.28.1.xcframework.zip", "992d8a0cc6014cccc3a7815c36bbff5e5a06833ea2c4d47dd43ef071f639cf9d"),
}
# All spec versions from the prior successful device dependency resolution.
PODS = {
    "AppAuth": "3.0.0", "AppCheckCore": "11.3.2", "GTMAppAuth": "6.0.0",
    "GTMSessionFetcher": "3.5.0", "GoogleDataTransport": "10.1.1",
    "GoogleSignIn": "10.1.0", "GoogleToolboxForMac": "4.2.1",
    "GoogleUtilities": "8.1.5", "MLKitCommon": "14.0.0",
    "MLKitDigitalInkRecognition": "8.0.0", "MLKitMDD": "10.0.0",
    "PromisesObjC": "2.4.1", "PromisesSwift": "2.4.1", "RecaptchaInterop": "101.0.0",
    "SSZipArchive": "2.6.0", "nanopb": "3.30910.0",
}
XCRUN = "/usr/bin/xcrun"
ROOT = Path.cwd()
REPORT = Path(os.environ["MODULE_PROBE_REPORT"])


def check(ok, message):
    if not ok:
        raise ValueError(message)


# Never inherit GitHub tokens or release/signing environment into vendor tooling.
def environment():
    return {key: os.environ[key] for key in (
        "PATH", "HOME", "DEVELOPER_DIR", "TMPDIR", "LANG", "LC_ALL", "SSL_CERT_FILE",
    ) if key in os.environ} | {"GIT_TERMINAL_PROMPT": "0", "COCOAPODS_DISABLE_STATS": "true"}


def capture(args, *, cwd=None):
    return subprocess.check_output([str(a) for a in args], cwd=cwd, env=environment(), text=True).strip()


def log_run(name, args, *, cwd=None, extra=None, required=True):
    env = environment() | (extra or {})
    log = REPORT / (name + ".log")
    with log.open("w") as out:
        result = subprocess.run([str(a) for a in args], cwd=cwd, env=env, stdout=out, stderr=subprocess.STDOUT)
    print(f"{name}: {'passed' if result.returncode == 0 else 'failed'} ({result.returncode})", flush=True)
    if result.returncode != 0:
        lines = log.read_text(errors="replace").splitlines()
        prefix = str(ROOT / "ios") + "/"
        diagnostics = list(dict.fromkeys(
            line.removeprefix(prefix) for line in lines
            if line.startswith(prefix) and re.search(r"\.swift:\d+:\d+: error:", line)
        ))
        if diagnostics:
            print("First-party compiler errors:\n" + "\n".join(diagnostics[:100]), flush=True)
        print("\n".join(lines[-75:]), flush=True)
    if required:
        check(result.returncode == 0, f"{name} did not pass")
    return result.returncode


def checkout_pin(name, folder):
    url, revision = PINS[name]
    folder.mkdir()
    log_run("fetch-" + name, ["git", "init", "-q", folder])
    log_run("download-" + name, ["git", "-C", folder, "fetch", "--no-tags", "--depth=1",
                                 url, revision])
    log_run("checkout-" + name, ["git", "-C", folder, "checkout", "--detach", "--quiet", "FETCH_HEAD"])
    check(capture(["git", "rev-parse", "HEAD"], cwd=folder) == revision, f"unexpected {name} revision")
    return folder


def unpack_bin(name, folder):
    url, digest = BIN[name]
    archive = folder.with_suffix(".zip")
    log_run("download-" + name, ["/usr/bin/curl", "--fail", "--silent", "--show-error", "--location",
                                 "--max-time", "180", "--proto", "=https", "--proto-redir", "=https",
                                 url, "--output", archive])
    with archive.open("rb") as file:
        h = hashlib.sha256()
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            h.update(chunk)
        check(h.hexdigest() == digest, f"{name} digest mismatch")
    with ZipFile(archive) as z:
        items = z.infolist()
        check(sum(i.file_size for i in items) <= 1000 * 1024 * 1024, "unexpected expanded archive size")
        for item in items:
            member = PurePosixPath(item.filename)
            check(not member.is_absolute() and ".." not in member.parts and
                  not stat.S_ISLNK(item.external_attr >> 16), "unsafe dependency archive entry")
        z.extractall(folder)
    bundles = list(folder.rglob("*.xcframework"))
    check(len(bundles) == 1, f"expected one {name} XCFramework")
    return bundles[0]


def swift_sources(project, target):
    build = [o for o in project.values()
             if o.get("isa") == "PBXNativeTarget" and o.get("name") == target]
    check(len(build) == 1, f"could not identify {target}")
    phases = [project[b] for b in build[0]["buildPhases"] if project[b]["isa"] == "PBXSourcesBuildPhase"]
    check(len(phases) == 1, f"could not identify {target} source phase")
    assigned = []
    for item in phases[0]["files"]:
        f = project[project[item]["fileRef"]]["path"]
        check(f.endswith(".swift"), f"unexpected non-Swift input in {target}")
        assigned.append(Path(f).name)
    files = sorted((ROOT / "ios" / target).rglob("*.swift"))
    check(Counter(f.name for f in files) == Counter(assigned) and
          len({f.name for f in files}) == len(files), f"{target} membership drift")
    return files


def slice_paths(bundle, simulator):
    with (bundle / "Info.plist").open("rb") as f:
        available = plistlib.load(f)["AvailableLibraries"]
    match = [x for x in available if x["SupportedPlatform"] == "ios" and
             x.get("SupportedPlatformVariant") == ("simulator" if simulator else None)
             and "arm64" in x["SupportedArchitectures"]]
    check(len(match) == 1, f"missing or ambiguous Apple arm64 XCFramework slice: {bundle.name}")
    spec = match[0]
    folder = bundle / spec["LibraryIdentifier"]
    check(folder.resolve().is_relative_to(bundle.resolve()), "invalid framework slice path")
    flags = []
    if spec.get("HeadersPath"):
        include = folder / spec["HeadersPath"]
        check(include.resolve().is_relative_to(folder.resolve()) and include.is_dir(),
              "invalid framework header path")
        flags += ["-I", include, "-Xcc", "-I" + str(include)]
    if spec["LibraryPath"].endswith(".framework"):
        flags += ["-F", folder]
    for mapping in sorted(folder.rglob("*.modulemap")):
        flags += ["-Xcc", "-fmodule-map-file=" + str(mapping)]
    return flags


def pods_import_flags(scratch):
    temp = scratch / "device-pods"
    temp.mkdir()
    shutil.copytree(ROOT / "ios" / "MilesWrite.xcodeproj", temp / "MilesWrite.xcodeproj")
    for target in ("MilesWrite", "MilesWriteTests", "MilesWriteUITests", "StudyWidget", "NoteOCR"):
        (temp / target).symlink_to(ROOT / "ios" / target, target_is_directory=True)
    original = (ROOT / "ios" / "Podfile").read_text()
    needle = "  pod 'GoogleSignIn', '10.1.0'\n"
    check(original.count(needle) == 1 and "pod 'MLKitDigitalInkRecognition', '8.0.0'" in original,
          "current direct Pod pins differ from reviewed graph")
    # Pin only previously observed vendor packages; refuse an unexpected resolved version.
    extra = "\n".join(f"  pod '{name}', '{version}'" for name, version in PODS.items()
                      if name not in ("GoogleSignIn", "MLKitDigitalInkRecognition")) + "\n"
    (temp / "Podfile").write_text(original.replace(needle, needle + extra))
    log_run("device-pod-headers", ["pod", "install", "--project-directory=" + str(temp)],
            cwd=temp, extra={"MILES_DEVICE_COPY": "1", "MILES_DEVICE_MODE": "verify"})
    lock = (temp / "Podfile.lock").read_text().split("DEPENDENCIES:")[0]
    specs = {}
    for name, version in re.findall(r"^  - ([A-Za-z0-9_/-]+) \(([0-9][^)]*)\)", lock, re.M):
        key = name.split("/")[0]
        check(key not in specs or specs[key] == version, f"inconsistent pod versions for {key}")
        specs[key] = version
    check(specs == PODS, "scratch CocoaPods versions differ from reviewed device graph")
    pods = temp / "Pods"
    headers = pods / "Headers/Public"
    app_flag = ["-D", "COCOAPODS", "-Xcc", "-DCOCOAPODS=1"]
    flags = ["-I", headers, "-Xcc", "-I" + str(headers)]
    for folder in sorted(x for x in headers.iterdir() if x.is_dir()):
        flags += ["-I", folder, "-Xcc", "-I" + str(folder)]
    # Use generated modular public headers, plus the actual prebuilt MLKit slice.
    seen = set()
    for mapping in sorted(headers.rglob("*.modulemap")):
        real = mapping.resolve()
        if real not in seen:
            flags += ["-Xcc", "-fmodule-map-file=" + str(mapping)]
            seen.add(real)
    for name in ("MLKitCommon", "MLKitDigitalInkRecognition", "MLKitMDD"):
        folder = pods / name / "Frameworks"
        if folder.exists():
            flags += ["-F", folder]
        for xc in (pods / name).rglob("*.xcframework"):
            flags += slice_paths(xc, False)
    return app_flag + flags


def swift_base(sdk, target):
    sdk_root = capture([XCRUN, "--sdk", sdk, "--show-sdk-path"])
    platform = Path(capture([XCRUN, "--sdk", sdk, "--show-sdk-platform-path"]))
    check("27.1.sdk" in sdk_root, "expected pinned Apple SDK 27.1")
    return [XCRUN, "--sdk", sdk, "swiftc", "-sdk", sdk_root, "-target", target,
            "-parse-as-library", "-no-color-diagnostics",
            "-F", platform / "Developer/Library/Frameworks",
            "-F", Path(sdk_root) / "Developer/Library/Frameworks"]


def xctest_flags(sdk):
    platform = Path(capture([XCRUN, "--sdk", sdk, "--show-sdk-platform-path"]))
    overlay = platform / "Developer/usr/lib"
    check(overlay.is_dir(), "Xcode Swift XCTest overlay search path missing")
    return ["-Isystem", overlay, "-module-alias", "Testing=_Testing_Unavailable",
            "-enable-testing", "-enable-bare-slash-regex",
            "-enable-experimental-feature", "DebugDescriptionMacro", "-Xcc", "-DDEBUG=1"]


def swift_modules(scratch, apple, sim, swiftmath, zip_source, sherpa_source, sherpa_bin, onnx_bin):
    output = scratch / ("sim-modules" if sim else "ios-modules")
    output.mkdir()
    name = "sim" if sim else "ios"
    resource = output / "SwiftMath_resource_bundle_accessor.swift"
    resource.write_text('import Foundation\nextension Bundle { static let module: Bundle = {\n'
                        '  let url = Bundle.main.bundleURL.appendingPathComponent("SwiftMath_SwiftMath.bundle")\n'
                        '  guard let bundle = Bundle(url: url) else { fatalError("missing SwiftMath resource bundle") }\n'
                        '  return bundle\n}() }\n')
    swiftmath_sources = sorted((swiftmath / "Sources/SwiftMath").rglob("*.swift"))
    zip_sources = sorted((zip_source / "Sources/ZIPFoundation").rglob("*.swift"))
    check(swiftmath_sources and zip_sources, "missing genuine pinned Swift package sources")
    sherpa_flags = slice_paths(sherpa_bin, sim) + slice_paths(onnx_bin, sim)
    for dep, paths, flags in (
        ("SwiftMath", swiftmath_sources + [resource], ["-D", "SWIFT_MODULE_RESOURCE_BUNDLE_AVAILABLE"]),
        ("ZIPFoundation", zip_sources, []),
        ("SherpaOnnx", [sherpa_source / "swift-api-examples/SherpaOnnx.swift"], sherpa_flags),
    ):
        log_run(name + "-module-" + dep, apple + ["-swift-version", "5", "-D", "SWIFT_PACKAGE",
                "-emit-module", "-module-name", dep, "-emit-module-path", output / (dep + ".swiftmodule")]
                + flags + paths)
    local_note = ROOT / "ios/NoteOCR/Sources/NoteOCR/include/NoteOCR.h"
    module_map = output / "NoteOCR.modulemap"
    module_map.write_text(f'module NoteOCR {{ header "{local_note}" export * }}\n')
    return output, ["-I", output, "-Xcc", "-fmodule-map-file=" + str(module_map)] + sherpa_flags


def report_flags():
    # This changes whether the compiler keeps diagnosing after a failure, not
    # whether diagnostics fail the command. Use only if both binaries support it.
    flag = "-continue-building-after-errors"
    frontend = capture([XCRUN, "--sdk", "iphoneos", "swiftc", "-frontend", "-help-hidden"])
    driver_ok = log_run("swift-driver-continue-option-sanity",
                        [XCRUN, "--sdk", "iphoneos", "swiftc", flag, "--version"], required=False)
    if not driver_ok and flag in frontend:
        print("Swift driver and frontend support diagnostic continuation.", flush=True)
        return [flag, "-Xfrontend", flag]
    print("No dual diagnostic continuation support; preserving compiler defaults.", flush=True)
    return []


def emit_checked(name, args, module, sources):
    code = log_run(name, args + ["-emit-module", "-emit-module-path", module] + sources,
                   required=False)
    if code:
        return code
    diagnostics = (REPORT / (name + ".log")).read_text(errors="replace")
    if re.search(r"(?m)^\s*(?:.*?\.swift:\d+:\d+:\s*)?(?:fatal )?error:", diagnostics):
        print(f"{name}: compiler emitted errors despite success exit.", flush=True)
        return 1
    if not module.is_file() or module.stat().st_size == 0:
        print(f"{name}: no nonempty Swift module emitted.", flush=True)
        return 1
    return 0


def check_device(scratch, files, tests, swiftmath, zip_source, sherpa, sherpa_bin, onnx_bin):
    device = swift_base("iphoneos", "arm64-apple-ios17.0")
    output, deps = swift_modules(scratch, device, False, swiftmath, zip_source, sherpa, sherpa_bin, onnx_bin)
    deps += pods_import_flags(scratch)
    smoke = output / "import_probe.swift"
    imports = ("SwiftMath", "ZIPFoundation", "SherpaOnnx", "NoteOCR", "GoogleSignIn",
               "MLKitCommon", "MLKitDigitalInkRecognition")
    smoke.write_text("".join(f"import {mod}\n" for mod in imports))
    log_run("ios-real-module-imports", device + ["-swift-version", "6", "-typecheck"] + deps + [smoke])
    project_flags = ["-strict-concurrency=complete", "-enable-bare-slash-regex",
                     "-enable-experimental-feature", "DebugDescriptionMacro"]
    debug_flags = ["-Onone", "-D", "DEBUG", "-enable-testing", "-Xcc", "-DDEBUG=1"]
    common = device + project_flags + report_flags() + ["-swift-version", "6", "-module-name", "MilesWrite"] + deps
    release = scratch / "app-release-module"
    release.mkdir()
    rel = emit_checked("ios-app-swift6-release-module", common + ["-O"],
                       release / "MilesWrite.swiftmodule", files)
    debug = emit_checked("ios-app-swift6-debug-testable-module", common + debug_flags,
                         output / "MilesWrite.swiftmodule", files)
    if debug:
        print("BLOCKER: no exact Swift 6 testable App module; native XCTest not presented as checked.", flush=True)
        return 1
    unit = log_run("ios-unit-swift6-debug-module", device + ["-swift-version", "6",
                   "-strict-concurrency=complete", "-Onone", "-D", "DEBUG",
                   "-module-name", "MilesWriteTests", "-emit-module", "-emit-module-path",
                   scratch / "MilesWriteTests.swiftmodule"]
                   + xctest_flags("iphoneos") + deps + tests, required=False)
    return int(bool(rel or unit))


def main():
    RECORD = REPORT / "source.txt"
    sha = capture(["git", "rev-parse", "HEAD"])
    app = ROOT / "ios/MilesWrite.xcodeproj/project.pbxproj"
    content = subprocess.check_output(["/usr/bin/plutil", "-convert", "xml1", "-o", "-", app],
                                      env=environment())
    project = plistlib.loads(content)["objects"]
    targets = ("MilesWrite", "MilesWriteTests", "MilesWriteUITests")
    for target in targets:
        native = next(o for o in project.values()
                      if o.get("isa") == "PBXNativeTarget" and o.get("name") == target)
        conf_list = project[native["buildConfigurationList"]]
        modes = {project[key]["name"]: str(project[key]["buildSettings"].get("SWIFT_VERSION"))
                 for key in conf_list["buildConfigurations"]}
        check(modes == {"Debug": "6.0", "Release": "6.0"}, f"{target} did not opt into Swift 6 in both configurations")
    app_src, unit_src, ui_src = [swift_sources(project, target) for target in targets]
    RECORD.write_text(f"{sha}\nAPP={len(app_src)} UNIT={len(unit_src)} UI={len(ui_src)}\n"
                      f"{capture([XCRUN, 'swiftc', '--version'])}\n")
    print(RECORD.read_text(), flush=True)
    with tempfile.TemporaryDirectory(prefix="swift6-module-only-", dir=os.environ.get("RUNNER_TEMP")) as td:
        scratch = Path(td)
        # The UI target admits only iphonesimulator. Compile a scratch Swift
        # module with that ABI, not CoreSimulator, linking, or execution.
        ui = log_run("sim-sdk-ui-swift6-debug-module",
                     swift_base("iphonesimulator", "arm64-apple-ios17.0-simulator")
                     + ["-swift-version", "6", "-strict-concurrency=complete", "-Onone", "-D", "DEBUG",
                        "-module-name", "MilesWriteUITests", "-emit-module", "-emit-module-path",
                        scratch / "MilesWriteUITests.swiftmodule"]
                     + xctest_flags("iphonesimulator") + ui_src, required=False)
        swiftmath, zip_source, sherpa = [checkout_pin(name, scratch / name) for name in PINS]
        sherpa_bin, onnx_bin = [unpack_bin(name, scratch / name) for name in BIN]
        device_failed = check_device(scratch, app_src, unit_src, swiftmath, zip_source,
                                     sherpa, sherpa_bin, onnx_bin)
    if ui or device_failed:
        sys.exit(1)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, StopIteration, subprocess.CalledProcessError) as exc:
        sys.exit(f"Module-only probe blocked: {exc}")

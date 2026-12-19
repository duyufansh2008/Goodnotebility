"""Inventory Swift 5 Debug diagnostics for the four Xcode targets, without changing the checkout.

Run on a Mac with the CI Xcode selected: python3 ios/ci/concurrency-inventory.py
Uses committed source at HEAD, including package locks; never signs or archives.
This is build-for-testing, not an XCTest pass or a Swift 6 compatibility certificate.
"""

import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

TARGETS = {"MilesWrite", "StudyWidget", "MilesWriteTests", "MilesWriteUITests"}
PROJECT = Path("ios/MilesWrite.xcodeproj")


def configure(project):
    objects = project["objects"]
    seen = set()
    for obj in objects.values():
        if obj.get("isa") != "PBXNativeTarget" or obj["name"] not in TARGETS:
            continue
        configs = objects[obj["buildConfigurationList"]]["buildConfigurations"]
        debug, = [objects[key] for key in configs if objects[key]["name"] == "Debug"]
        # Target only. Do not override SwiftPM/Pods, Release, or runtime isolation.
        debug["buildSettings"].update(SWIFT_VERSION="5.0", SWIFT_STRICT_CONCURRENCY="complete")
        seen.add(obj["name"])
    if seen != TARGETS:
        raise ValueError(f"unexpected native targets: missing {TARGETS - seen}")


def diagnostics(lines, root):
    # Include *all* first-party Swift warnings, not a keyword guess at races.
    # Deduplicate the compiler's incremental/parallel repeats; retain distinct locations.
    regex = re.compile(r"^(.+?\.swift):(\d+):(\d+): (warning|error): (.+)$")
    result = set()
    for line in lines:
        match = regex.match(line.rstrip())
        if match:
            path, row, col, severity, message = match.groups()
            try:
                rel = (root / path).resolve().relative_to(root)
            except ValueError:
                continue
            if len(rel.parts) >= 3 and rel.parts[0] == "ios" and rel.parts[1] in TARGETS:
                result.add(f"{rel}:{row}:{col}: {severity}: {message}")
    return sorted(result)


def main():
    top = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=top, text=True).strip()
    out = Path(os.getenv("RUNNER_TEMP", tempfile.gettempdir()))
    report = out / "swift-concurrency-inventory.txt"
    toolchain = subprocess.check_output(["xcodebuild", "-version"], text=True)
    swift = subprocess.check_output(["xcrun", "swiftc", "-version"], text=True)
    report.write_text(f"Commit: {sha}\n{toolchain}{swift}\nStatus: setup in progress\n")
    with tempfile.TemporaryDirectory(dir=out) as temp:
        scratch = Path(temp).resolve()
        root = scratch / "source"
        root.mkdir()
        # Do not edit a developer's checkout or leave flags on the self-hosted runner.
        with subprocess.Popen(["git", "archive", sha], cwd=top, stdout=subprocess.PIPE) as archive:
            subprocess.run(["tar", "-x", "-C", root], stdin=archive.stdout, check=True)
            if archive.wait():
                raise RuntimeError("git archive failed")
        pbx = root / PROJECT / "project.pbxproj"
        xml = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(pbx)])
        project = plistlib.loads(xml)
        configure(project)
        pbx.write_bytes(plistlib.dumps(project))
        log = scratch / "compiler.log"
        command = ["xcodebuild", "-project", str(PROJECT), "-scheme", "MilesWrite",
                   "-configuration", "Debug", "-destination", "generic/platform=iOS Simulator",
                   "-derivedDataPath", str(scratch / "DerivedData"), "CODE_SIGNING_ALLOWED=NO",
                   "build-for-testing"]
        if cache := os.getenv("MILES_PACKAGE_CACHE_PATH"):
            command[1:1] = ["-packageCachePath", cache]
        with log.open("w") as stream:
            code = subprocess.run(command, cwd=root, stdout=stream, stderr=subprocess.STDOUT).returncode
        with log.open(errors="replace") as stream:
            findings = diagnostics(stream, root)
        status = "complete" if code == 0 else f"partial: xcodebuild exited {code}"
        with report.open("w") as stream:
            print(f"Commit: {sha}\n{toolchain}{swift}\nBuild inventory: {status}", file=stream)
            print("Swift 5, complete checking, Debug simulator, app/widget/unit/UI test targets.", file=stream)
            print("Unique first-party source-located Swift warnings and errors (not all are concurrency issues).", file=stream)
            for target in sorted(TARGETS):
                subset = [line for line in findings if line.startswith(f"ios/{target}/")]
                print(f"\n{target}: {len(subset)}", file=stream)
                print("\n".join(subset) or "(none emitted in scope)", file=stream)
        print(report.read_text(), flush=True)
        if code:
            # Dependency/setup failures are outside the first-party warning filter.
            subprocess.run(["tail", "-n", "100", str(log)])
        raise SystemExit(code)


if __name__ == "__main__":
    main()

"""Run a normal verification build on the persistent Mac. Never reuse a test result."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys

GIB = 1024**3


def package_key():
    # Project references, revisions and any committed transitive lock are inputs.
    return hashlib.sha256(subprocess.check_output([
        "git", "ls-tree", "-r", "HEAD", "--", "MilesWrite.xcodeproj", "NoteOCR/Package.swift",
        "Podfile", "Podfile.lock",
    ])).hexdigest()


def run(args):
    derived = Path(args[args.index("-derivedDataPath") + 1]).resolve()
    stamp = derived / "verified-package-inputs"
    key = package_key()
    if (derived / "SourcePackages/workspace-state.json").is_file() and stamp.is_file() and stamp.read_text() == key:
        print("Reusing verified SwiftPM inputs", flush=True)
        args = [*args, "-skipPackageUpdates"]
    # A failed or interrupted resolution must never qualify the next build as warm.
    stamp.unlink(missing_ok=True)
    with subprocess.Popen(["xcodebuild", *args, "-jobs", "5"]) as build:
        while True:
            try:
                status = build.wait(timeout=10)
                break
            except subprocess.TimeoutExpired:
                if shutil.disk_usage(Path.home()).free < 10 * GIB or shutil.disk_usage(derived.parent).free < 8 * GIB:
                    print("::error::Stopping Xcode to protect free disk space.", flush=True)
                    build.terminate()
                    try:
                        build.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        build.kill()
                    return 1
    if status == 0:
        stamp.write_text(key)
    return status


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:]))

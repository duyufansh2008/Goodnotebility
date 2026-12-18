"""Only move the single verified public Sherpa iOS download; never cache a build."""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import stat
import subprocess
import sys
import tempfile

# Exact existing package, not an upgrade. Both its Package.swift at
# 4d40f91e0ddedf4bc7937aee5a2ca5862785a745 and release metadata agree.
URL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-static.xcframework.zip"
DIGEST = "4a4e58ea56acfb240003cb2fcf15c88117b3afbc75e779ab7fa12c7a005c8979"
SIZE = 24640069
PROJECT = Path("ios/MilesWrite.xcodeproj/project.pbxproj")
LOCK = PROJECT.parent / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
STAGE = Path("ios/build/ci-sherpa-archive-v1")
FILE = STAGE / "archive.zip"
# SwiftPM Workspace.BinaryArtifactsManager stores archives by URL as a C99 identifier.
ARCHIVE = re.sub(r"[^A-Za-z0-9_]", "_", URL)


def command(*args):
    return subprocess.check_output(args, text=True, timeout=20).strip()


def eligible(env, head):
    return (env.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
            and env.get("GITHUB_REF") == "refs/heads/main"
            and re.fullmatch(r"[0-9a-f]{40}", head) is not None
            and head == env.get("GITHUB_SHA") and env.get("RUNNER_OS") == "macOS")


def matches_project(project):
    # Match the URL and exact version in the SAME package requirement.
    return bool(re.search(
        rb'repositoryURL\s*=\s*"https://github\.com/k2-fsa/sherpa-onnx\.git";'
        rb'\s*requirement\s*=\s*\{\s*kind\s*=\s*exactVersion;\s*version\s*=\s*2\.0\.4;\s*\};',
        project))


def has_local_downloads(cache_root):
    # A warm persistent Mac already has a better path than an Actions round trip.
    # Do not redirect its resolver into a new, empty cache just to reuse one ZIP.
    return any(next((cache_root / lane).iterdir(), None) is not None
               for lane in ("artifacts", "repositories") if (cache_root / lane).is_dir())


def key(project, lock, identities):
    data = [DIGEST, hashlib.sha256(project).hexdigest(),
            hashlib.sha256(lock).hexdigest() if lock is not None else "no-committed-lock",
            *identities]
    return "ios-sherpa-public-v1-" + hashlib.sha256(json.dumps(data).encode()).hexdigest()


def dirs(path, *, create=False):
    # Never follow a symlink in our workspace staging path.
    for d in (*reversed(path.parents), path):
        if create and not d.exists():
            d.mkdir(mode=0o700)
        if not stat.S_ISDIR(d.lstat().st_mode):
            raise ValueError("non-directory or symlink in cache path")


def transfer(source, target, size=SIZE, digest=DIGEST):
    """Read at most one known, regular archive and publish only matching bytes atomically."""
    dirs(source.parent)
    dirs(target.parent, create=True)
    with os.fdopen(os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as src:
        info = os.fstat(src.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size != size:
            return False
        h = hashlib.sha256()
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as tmp:
            path = Path(tmp.name)
            try:
                left = size
                while left:
                    chunk = src.read(min(1 << 20, left))
                    if not chunk:
                        return False
                    left -= len(chunk)
                    h.update(chunk)
                    tmp.write(chunk)
                if src.read(1) or h.hexdigest() != digest:
                    return False
                tmp.flush()
                os.replace(path, target)
                return True
            finally:
                path.unlink(missing_ok=True)


def emit(file_key, name, value):
    if "\n" in value or "\r" in value:
        raise ValueError("unexpected newline")
    with open(os.environ[file_key], "a", encoding="utf-8") as output:
        print(f"{name}={value}", file=output)


def run(phase):
    if not eligible(os.environ, command("git", "rev-parse", "HEAD")):
        return
    if phase == "prepare":
        project = PROJECT.read_bytes()
        if not matches_project(project):
            return
        if has_local_downloads(Path.home() / "Library/Caches/org.swift.swiftpm"):
            print("Existing SwiftPM download cache found; leaving the native resolver unchanged.")
            return
        # Only a committed lock is an input; never substitute the mutable one generated later.
        tracked = subprocess.run(["git", "ls-files", "--error-unmatch", "--", str(LOCK)],
                                 capture_output=True).returncode == 0
        lock = subprocess.check_output(["git", "show", f"HEAD:{LOCK}"]) if tracked else None
        cache_key = key(project, lock, [platform.mac_ver()[0], command("sw_vers", "-buildVersion"),
                      platform.machine(), command("xcodebuild", "-version"), command("xcrun", "swiftc", "--version"),
                      command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"),
                      command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-build-version")])
        dirs(STAGE.parent, create=True)
        STAGE.mkdir(mode=0o700)  # Decline a preexisting stage instead of trusting stale data.
        work = Path(tempfile.mkdtemp(prefix="ios-swiftpm-", dir=os.environ["RUNNER_TEMP"])).resolve()
        (work / "artifacts").mkdir()
        emit("GITHUB_ENV", "MILES_PACKAGE_CACHE_PATH", str(work))
        emit("GITHUB_ENV", "MILES_ARCHIVE_CACHE_KEY", cache_key)
        emit("GITHUB_OUTPUT", "key", cache_key)
        return
    if not os.environ.get("MILES_ARCHIVE_CACHE_KEY"):
        return
    work = Path(os.environ["MILES_PACKAGE_CACHE_PATH"])
    if not work.is_absolute() or work.parent != Path(os.environ["RUNNER_TEMP"]).resolve() or not work.name.startswith("ios-swiftpm-"):
        raise ValueError("unexpected job cache directory")
    native = work / "artifacts" / ARCHIVE
    if phase == "restore":
        if transfer(FILE, native):
            emit("GITHUB_ENV", "MILES_ARCHIVE_CACHE_HIT", "true")
            print("Verified and staged 24,640,069 bytes of public Sherpa iOS archive; SwiftPM still validates it.")
        else:
            print("Rejected invalid archive; SwiftPM will use its normal download.")
    elif phase == "collect":
        if transfer(native, FILE):
            emit("GITHUB_OUTPUT", "ready", "true")
        else:
            print("No matching SwiftPM download to save.")
    elif phase == "cleanup":
        dirs(STAGE)
        FILE.unlink(missing_ok=True)
        STAGE.rmdir()
    else:
        raise ValueError("unknown cache phase")


if __name__ == "__main__":
    try:
        run(sys.argv[1])
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        # Cache is optional. No download, package resolution, compilation or test can pass on this alone.
        print(f"Archive cache inactive ({type(error).__name__}); ordinary package handling remains in effect.")

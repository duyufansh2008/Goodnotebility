"""Build and move only the MilesWrite simulator test products, never a device build.

Trusted checkout + same workflow run only. The metadata detects incompatible checkouts and
runners; it is NOT a signature or permission to run a bundle from another run/repository.
"""
import argparse
import hashlib
import json
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import uuid
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "ios"
PROJECT = IOS / "MilesWrite.xcodeproj"
LOCK = PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PRODUCTS = "Debug-iphonesimulator"
RUN = "MilesWrite.xctestrun"
META = "contract.json"
HOSTS = ("MilesWrite.app", "MilesWriteUITests-Runner.app")
TESTS = {"MilesWriteTests", "MilesWriteUITests"}
LIMIT = 4 * 1024 ** 3
MAX_FILES = 80000
BLOB_MIN = 256 * 1024
BLOB_PROOF = "MILESWRITE.sha256"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def output(*args):
    return subprocess.check_output(args, text=True, cwd=ROOT).strip()


def fingerprint(sha):
    require(re.fullmatch("[a-f0-9]{40}", sha) and output("git", "rev-parse", "HEAD") == sha,
            "expected the exact checked-out commit SHA")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--", "ios"], cwd=ROOT, check=True)
    arch = platform.machine()
    require(arch in ("arm64", "x86_64"), "unsupported runner architecture")
    return {"version": 1, "sha": sha, "arch": arch, "scheme": "MilesWrite", "config": "Debug",
            "targets": sorted(TESTS), "xcode": output("xcodebuild", "-version"),
            "sdk": output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-build-version")}


def digest(path):
    with path.open("rb") as f:
        h = hashlib.sha256()
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def pins(path):
    # Hash normalized identities and immutable revisions, never store package URLs or credentials.
    lock = json.loads(path.read_text())
    entries = lock["pins"]
    states = {}
    for entry in entries:
        key, rev = entry["identity"], entry["state"]["revision"]
        require(isinstance(key, str) and key not in states and re.fullmatch("[0-9a-f]{40,64}", rev),
                "missing or duplicate SwiftPM pin")
        states[key] = rev
    require(states, "empty resolved package graph")
    return hashlib.sha256(json.dumps(states, sort_keys=True).encode()).hexdigest()


def bundle(name):
    return (name in HOSTS or name == "StudyWidget.appex" or name in {t + ".xctest" for t in TESTS}
            or name.endswith((".bundle", ".framework")))


def archive_path(name):
    path = PurePosixPath(name)
    require(name and not path.is_absolute() and str(path) == name and ".." not in path.parts
            and "\\" not in name and not any(ord(c) < 32 for c in name), "unsafe product path")
    require(name in (META, RUN, PRODUCTS)
            or (len(path.parts) >= 2 and path.parts[0] == PRODUCTS and bundle(path.parts[1]))
            or (len(path.parts) >= 3 and path.parts[:2] == (PRODUCTS, "PackageFrameworks")
                and path.parts[2].endswith(".framework")),
            "unexpected simulator product: " + name)
    require(not any(re.search(r"\.(?:mobileprovision|provisionprofile|p12|pfx|ipa|xcarchive)$", p, re.I)
                    for p in path.parts), "refusing device or signing material")
    return path


def safe_link(item):
    # Only relative links inside the same app/framework/bundle. No extraction through links.
    target = PurePosixPath(item.linkname)
    require(not target.is_absolute() and "\\" not in item.linkname and len(PurePosixPath(item.name).parts) >= 2,
            "unsafe product link")
    resolved = os.path.normpath(str(PurePosixPath(item.name).parent / target))
    p = archive_path(resolved)
    origin = PurePosixPath(item.name).parts
    require((len(origin) == 2 and p.parts[0] == PRODUCTS and len(p.parts) >= 2) or p.parts[:2] == origin[:2],
            "link leaves its bundle")


def framework_binary(name):
    """Only direct framework executables; not resources, manifests or test receipts."""
    p = PurePosixPath(name)
    return (p.parts[:1] == (PRODUCTS,) and p.parent.name == p.name + ".framework"
            and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,150}", p.name) is not None)


def write_tar(path, products, plan, metadata):
    # This catalogue lives for one completed build. Delay reading a digest until a second
    # candidate matches the first one's framework name and size. Local paths never leave the job.
    pending, catalogue = {}, {}
    duplicate_bytes = logical_bytes = members = 0
    with tarfile.open(path, "x:") as tar:
        def add(node, dest):
            nonlocal duplicate_bytes, logical_bytes, members
            archive_path(dest)
            # Never emit filesystem hard links inferred by tarfile; only admit proven content records.
            tar.inodes.clear()
            info = tar.gettarinfo(str(node), dest)
            require(info and (info.isdir() or info.isfile() or info.issym()), "unexpected product file type")
            members += 1
            logical_bytes += info.size
            require(members <= MAX_FILES and logical_bytes <= LIMIT, "oversized simulator product tree")
            if info.issym():
                safe_link(info)
            info.uid = info.gid = 0
            info.uname = info.gname = ""
            if info.isfile():
                if framework_binary(dest) and BLOB_MIN <= info.size <= LIMIT:
                    key = (node.name, info.size)
                    if key not in pending and key not in catalogue:
                        pending[key] = (node, dest)
                    else:
                        if key in pending:
                            first, first_name = pending.pop(key)
                            catalogue[key] = {digest(first): first_name}
                        sha = digest(node)
                        origin = catalogue[key].get(sha)
                        if origin is not None:
                            duplicate_bytes += info.size
                            info.type, info.linkname, info.size = tarfile.LNKTYPE, origin, 0
                            info.pax_headers[BLOB_PROOF] = sha
                            tar.addfile(info)
                            return
                        catalogue[key][sha] = dest
                with node.open("rb") as data:
                    tar.addfile(info, data)
            else:
                tar.addfile(info)
            if info.isdir():
                for child in sorted(node.iterdir()):
                    add(child, dest + "/" + child.name)

        add(metadata, META)
        add(plan, RUN)
        for child in sorted((products / PRODUCTS).iterdir()):
            if child.name == "PackageFrameworks":
                require(child.is_dir() and not child.is_symlink(), "invalid package frameworks directory")
                for framework in sorted(child.glob("*.framework")):
                    add(framework, PRODUCTS + "/PackageFrameworks/" + framework.name)
            elif bundle(child.name):
                require(child.is_dir() and child.resolve(strict=True).is_relative_to(products),
                        "invalid simulator bundle root")
                add(child, PRODUCTS + "/" + child.name)

    return duplicate_bytes


def unpack(path, dest):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= LIMIT,
            "invalid or oversized product archive")
    require(dest.is_dir() and not dest.is_symlink() and not any(dest.iterdir()), "expected empty restore root")
    seen, links, bodies, total = set(), {}, {}, 0
    # Never ask the operating system or tarfile to resolve a hard link.
    with tarfile.open(path, "r:") as tar:
        for item in tar:
            p = archive_path(item.name)
            proof = item.pax_headers.get(BLOB_PROOF)
            body = None
            if item.islnk():
                body = bodies.get(item.linkname)
                require(body is not None and framework_binary(item.name) and item.size == 0
                        and p.name == PurePosixPath(item.linkname).name
                        and isinstance(proof, str) and re.fullmatch(r"[0-9a-f]{64}", proof),
                        "invalid framework content reference")
            else:
                require(proof is None, "unexpected framework content proof")
            total += body[1] if body else item.size
            require(len(seen) < MAX_FILES and total <= LIMIT and p not in seen and not any(parent in links for parent in p.parents),
                    "duplicate, oversized or linked product path")
            seen.add(p)
            require(item.isfile() or item.isdir() or item.issym() or body is not None, "unexpected tar member")
            target = dest / p
            target.parent.mkdir(parents=True, exist_ok=True)
            if item.isdir():
                target.mkdir(exist_ok=True)
            elif item.issym():
                safe_link(item)
                links[p] = item.linkname
            else:
                # Copy data only. Don't restore tar owners, special modes, links or file attributes.
                if body:
                    # Open only the earlier admitted regular file, not the archive's linkname.
                    # Each restored copy gets independent storage and its own original permissions.
                    h = hashlib.sha256()
                    with body[0].open("rb") as source, target.open("xb") as sink:
                        for chunk in iter(lambda: source.read(1024 * 1024), b""):
                            h.update(chunk)
                            sink.write(chunk)
                    require(h.hexdigest() == proof, "framework content digest mismatch")
                else:
                    with tar.extractfile(item) as source, target.open("xb") as sink:
                        shutil.copyfileobj(source, sink)
                    if (item.type in (tarfile.REGTYPE, tarfile.AREGTYPE)
                            and framework_binary(item.name) and item.size >= BLOB_MIN):
                        bodies[item.name] = (target, item.size)
                target.chmod(0o755 if item.mode & 0o111 else 0o644)
    # Materialize links last, so no archive member can be written through one.
    for p, link in links.items():
        (dest / p).symlink_to(link)
    require(all((dest / p).resolve(strict=True).is_relative_to(dest) for p in links), "invalid product link")


def validate_products(root, plan):
    require(all((root / PRODUCTS / h).is_dir() for h in HOSTS), "missing app or UI runner")
    with plan.open("rb") as file:
        doc = plistlib.load(file)
    if "TestConfigurations" in doc:
        targets = [t for config in doc["TestConfigurations"] if config.get("IsEnabled", True)
                   for t in config["TestTargets"] if t.get("IsEnabled", True)]
        named = [(t["BlueprintName"], t) for t in targets]
    else:
        named = [(k, v) for k, v in doc.items() if not k.startswith("__")]
    require({name for name, _ in named} == TESTS, "scheme test targets changed")
    for _, target in named:
        def resolve(path, host=None):
            key, sep, rest = path.partition("/")
            base = {"__TESTROOT__": root, "__TESTHOST__": host}.get(key)
            require(base and sep and not Path(rest).is_absolute() and ".." not in Path(rest).parts,
                    "non-relocatable test dependency: " + path)
            result = (base / rest).resolve(strict=True)
            require(result.is_relative_to(root), "test dependency leaves products")
            return result

        host = resolve(target["TestHostPath"])
        resolve(target["TestBundlePath"], host)
        if target.get("UITargetAppPath"):
            resolve(target["UITargetAppPath"], host)
        for path in target.get("DependentProductPaths", []):
            resolve(path, host)


def native_cache_settings(identity, scratch, env):
    # This is an experiment in one trusted workflow, not a new project/runner default.
    if env.get("MILES_NATIVE_COMPILATION_CACHE") != "true":
        return []
    if (env.get("GITHUB_EVENT_NAME") != "workflow_dispatch"
            or env.get("GITHUB_REPOSITORY") != "duyufansh2008/Goodnotebility"
            or env.get("GITHUB_WORKFLOW_REF") !=
            "duyufansh2008/Goodnotebility/.github/workflows/ios-split-pilot.yml@refs/heads/main"
            or env.get("GITHUB_REF") != "refs/heads/main" or env.get("GITHUB_SHA") != identity["sha"]
            or identity["xcode"].splitlines()[:1] != ["Xcode 27.1"]):
        print("Native compilation cache: not a supported manual main pilot; using normal settings.",
              file=sys.stderr)
        return []
    # scratch is private, freshly created for build() and never restored or uploaded.
    # Do not inherit the runner account's CAS or an optional remote-cache plugin.
    cas = scratch / "CompilationCache.noindex"
    cas.mkdir(mode=0o700)
    print("Native compilation cache: using a fresh job-local store; see Xcode remarks for actual reuse.")
    return ["COMPILATION_CACHE_ENABLE_CACHING=YES", "COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES",
            "COMPILATION_CACHE_CAS_PATH=" + str(cas), "COMPILATION_CACHE_ENABLE_PLUGIN=NO",
            "COMPILATION_CACHE_REMOTE_SERVICE_PATH="]


def build(args, identity):
    jobs = []
    if args.jobs is not None:
        require(1 <= args.jobs <= min(8, os.cpu_count() or 1), "invalid --jobs for this runner")
        jobs = ["-jobs", str(args.jobs)]
    dest = args.artifact.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    require(not list(dest.iterdir()), "output must be empty")
    # A fresh directory prevents stale build/test products joining a later artifact.
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td).resolve()
        common = ["xcodebuild", "-project", str(PROJECT), "-scheme", "MilesWrite",
                  "-derivedDataPath", str(tmp / "DerivedData")]
        cache = os.environ.get("MILES_PACKAGE_CACHE_PATH")
        if cache:
            require(Path(cache).is_absolute(), "package cache must be an absolute path")
            common += ["-packageCachePath", cache]
        # The project pins its direct dependencies but may not track a transitive lock.
        # Resolve once, record that exact graph, then prohibit automatic package-version changes.
        resolve = ["-onlyUsePackageVersionsFromResolvedFile"] if LOCK.is_file() else []
        subprocess.run(common + ["-resolvePackageDependencies", *resolve], cwd=IOS, check=True)
        before = pins(LOCK)
        subprocess.run(common + ["build-for-testing", "-configuration", "Debug", "-destination",
                       "generic/platform=iOS Simulator", "-onlyUsePackageVersionsFromResolvedFile",
                       "ARCHS=" + identity["arch"], *jobs, *native_cache_settings(identity, tmp, os.environ)], cwd=IOS, check=True)
        require(pins(LOCK) == before, "resolved package graph changed during build")
        products = tmp / "DerivedData/Build/Products"
        plans = list(products.glob("*.xctestrun"))
        require(len(plans) == 1, "expected one generated XCTest run specification")
        validate_products(products, plans[0])
        metadata = tmp / META
        metadata.write_text(json.dumps({**identity, "pins": before}, sort_keys=True))
        # Publish only a complete artifact, on the destination filesystem.
        with tempfile.TemporaryDirectory(dir=dest) as staging:
            archive = Path(staging) / "products.tar"
            duplicate_bytes = write_tar(archive, products, plans[0], metadata)
            print(f"Duplicate framework payload bytes omitted from this tar: {duplicate_bytes}")
            require(archive.stat().st_size <= LIMIT, "oversized simulator products")
            checksum = digest(archive)
            archive.rename(dest / "products.tar")
            print("products_sha256=" + checksum)
            if os.environ.get("GITHUB_OUTPUT"):
                with open(os.environ["GITHUB_OUTPUT"], "a") as out:
                    print("products_sha256=" + checksum, file=out)


# Independent of the generated plan: editing a plan cannot silently opt a new
# method, shared fixture or whole class into parallel execution.
PARALLEL_CORE = frozenset("MilesWriteTests/" + case for case in (
    "InkModelTests/testHoverCursorCapsLeadAndRejectsTurns",
    "InkModelTests/testIncrementalCorrectionDedupAndContactWinding",
    "InkModelTests/testWebReferenceCommittedInk",
    "InkModelTests/testWebShapesAndWindingCue",
    "TutorStudioTests/testGraphPreservesFunctionAndRegeneratesGeometry",
))


def parallel_settings(args, identity, env):
    if env.get("MILES_PARALLEL_CORE") != "true":
        return ["-parallel-testing-enabled", "NO"]
    repo = "duyufansh2008/Goodnotebility"
    require(env.get("GITHUB_REPOSITORY") == repo and env.get("GITHUB_REF") == "refs/heads/main"
            and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch" and env.get("GITHUB_SHA") == identity["sha"]
            and env.get("GITHUB_WORKFLOW_REF") == f"{repo}/.github/workflows/ios-split-pilot.yml@refs/heads/main"
            and env.get("SHARD") == "core", "parallel Core is restricted to its manual main pilot")
    require(env.get("RUNNER_ENVIRONMENT") == "github-hosted" or env.get("MILES_DISPOSABLE_MAC") == "true",
            "parallel Core needs a disposable Mac; never leave Xcode worker clones on a shared runner")
    require(identity["xcode"].splitlines()[:1] == ["Xcode 27.1"] and (os.cpu_count() or 1) >= 2,
            "parallel Core requires the pinned Xcode 27.1 and two logical CPUs")
    require(not args.skip and len(args.only) == len(PARALLEL_CORE) and set(args.only) == PARALLEL_CORE,
            "parallel Core requires all and only the explicitly audited individual methods")
    # Check this installation, not just its advertised version number.
    help_text = subprocess.run(["xcodebuild", "-help"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, check=True, timeout=30).stdout
    require(all(re.search(r"(?<![\w-])" + re.escape(flag) + r"(?![\w-])", help_text)
                for flag in ("-parallel-testing-enabled", "-parallel-testing-worker-count")),
            "installed xcodebuild does not advertise the Core worker controls")
    return ["-parallel-testing-enabled", "YES", "-parallel-testing-worker-count", "2"]


def test(args, identity):
    device = str(uuid.UUID(args.device)).upper()
    sims = json.loads(output("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    require(any(re.search(r"\.iOS-\d+(?:-\d+)*$", runtime) and s.get("udid", "").upper() == device
                and s.get("deviceTypeIdentifier", "").startswith("com.apple.CoreSimulator.SimDeviceType.iPad-")
                for runtime, values in sims.items() for s in values),
            "destination is not an available iPad simulator")
    selectors = []
    for opt, values in (("only", args.only), ("skip", args.skip)):
        for s in values:
            require(re.fullmatch(r"MilesWrite(?:UI)?Tests(?:/[A-Za-z_]\w*){0,2}", s),
                    "invalid MilesWrite XCTest selector")
            selectors.append("-" + opt + "-testing:" + s)
    result = args.result.resolve()
    require(result.suffix == ".xcresult" and not result.exists(), "expected a new .xcresult result bundle")
    result.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as td:
        root = Path(td).resolve()
        archive = args.artifact / "products.tar"
        require(re.fullmatch("[a-f0-9]{64}", args.digest) and not archive.is_symlink()
                and archive.is_file() and archive.stat().st_size <= LIMIT
                and digest(archive) == args.digest, "simulator product digest mismatch")
        unpack(archive, root)
        stamp = json.loads((root / META).read_text())
        graph = stamp.pop("pins")
        require(stamp == identity and re.fullmatch("[a-f0-9]{64}", graph), "incompatible test artifact")
        if LOCK.exists():
            require(pins(LOCK) == graph, "checkout dependency graph differs")
        validate_products(root, root / RUN)
        subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(root / RUN),
                        "-destination", "platform=iOS Simulator,id=" + device,
                        *parallel_settings(args, identity, os.environ), "-resultBundlePath", str(result), *selectors],
                       env={**os.environ, "TEST_RUNNER_MILESWRITE_PREVIEWS": "0"}, cwd=IOS, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("build", "test"):
        p = commands.add_parser(name)
        p.add_argument("--artifact", type=Path, required=True)
        p.add_argument("--sha", required=True)
        if name == "build":
            p.add_argument("--jobs", type=int)
        else:
            p.add_argument("--digest", required=True, help="SHA256 from the producing job, not the archive")
            p.add_argument("--device", required=True)
            p.add_argument("--result", type=Path, required=True)
            p.add_argument("--only", action="append", default=[])
            p.add_argument("--skip", action="append", default=[])
    args = parser.parse_args()
    (build if args.command == "build" else test)(args, fingerprint(args.sha))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, tarfile.TarError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as exc:
        sys.exit(f"simulator test products: {exc}")

"""One local simulator product index, consumed only by focused diagnostics."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import shutil
import re

from sim_products import digest, validate_products

INDEX = "diagnostic-products.json"


def compilation_cache(derived, free_system, free_storage):
    # The private Mac's preflight has already pinned Xcode and the physical
    # work volume. Keep the diagnostic CAS scoped to that Xcode and trust tier.
    if free_system < 24 or free_storage < 60:
        return []
    base = derived.parent
    # One listener runs one build at a time. Reuse only content-addressed
    # compiler entries between review slots, never DerivedData or test products.
    slot = base.parent
    if (base.name == "simulator" and re.fullmatch(r"slot-[0-3]", slot.name)
            and slot.parent.name == "Xcode-27C47" and slot.parent.parent.name == "review"):
        base = slot.parent / "simulator"
        if base.resolve() != base:
            return []
    cache = base / "FocusedCompilationCache.noindex"
    if cache.is_symlink():
        return []
    # A review slot can be the first build on a newly provisioned listener.
    cache.mkdir(parents=True, exist_ok=True, mode=0o700)
    return ["COMPILATION_CACHE_ENABLE_CACHING=YES", "COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES",
            "COMPILATION_CACHE_CAS_PATH=" + str(cache), "COMPILATION_CACHE_ENABLE_PLUGIN=NO",
            "COMPILATION_CACHE_REMOTE_SERVICE_PATH="]


def product_digest(root):
    # Include the plan, executable modes, resources, bundle paths and framework
    # link targets. Never read an external file through a cached symlink.
    h = hashlib.sha256()
    for directory, dirs, files in os.walk(root, followlinks=False, onerror=fail_walk):
        dirs.sort()
        for name in dirs + sorted(files):
            path = Path(directory) / name
            if path.is_symlink():
                if not path.resolve(strict=True).is_relative_to(root):
                    raise ValueError("external product link")
                item = ["link", os.readlink(path)]
            elif path.is_dir():
                item = ["dir"]
            elif path.is_file():
                item = ["file", digest(path)]
            else:
                raise ValueError("unknown product type")
            h.update(json.dumps([str(path.relative_to(root)), path.lstat().st_mode, item]).encode())
    return h.hexdigest()


def fail_walk(error):
    raise error


def target_sha():
    # For a labeled PR, GITHUB_SHA identifies the merge preview, not the tested head.
    return os.environ.get("RECHECK_SHA", os.environ.get("GITHUB_SHA", ""))


def snapshot(derived, products=None):
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if sha != target_sha():
        raise ValueError("not the workflow checkout")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--", ".", "../shared/tutor-prompts.json"], check=True)
    root = products or derived / "Build/Products"
    if root.resolve(strict=True) != root:
        raise ValueError("indirect products root")
    plan, = root.glob("*.xctestrun")
    if plan.is_symlink() or not plan.is_file():
        raise ValueError("missing plan")
    validate_products(root, plan)
    return {"sha": sha, "toolchain": str(derived), "plan": plan.name,
            "packages": digest(derived / "SourcePackages/workspace-state.json"),
            "products": product_digest(root)}


def history(derived):
    directory = derived.parent / "recheck-history"
    if directory.is_symlink() or directory.resolve() != directory:
        raise ValueError("indirect diagnostic directory")
    return directory


def remember(derived):
    data = snapshot(derived)
    with (derived / INDEX).open("x") as out:
        json.dump(data, out)
    if (not os.environ.get("MILES_SIMULATOR_CACHE") or not re.fullmatch("[a-f0-9]{40}", data["sha"])
            or shutil.disk_usage(derived).free < 90 * 1024**3):
        return
    directory = history(derived)
    directory.mkdir(mode=0o700, exist_ok=True)
    dest = directory / data["sha"]
    with tempfile.TemporaryDirectory(dir=directory) as scratch:
        tmp = Path(scratch) / "snapshot"
        tmp.mkdir()
        subprocess.run(["/bin/cp", "-cR", str(derived / "Build/Products"), str(tmp / "Products")],
                       check=True, timeout=90)
        (tmp / INDEX).write_text(json.dumps(data))
        if dest.is_dir() and not dest.is_symlink():
            shutil.rmtree(dest)
        tmp.rename(dest)
    # The native runner owns this directory exclusively. Never sweep other caches.
    entries = [path for path in directory.iterdir() if re.fullmatch("[a-f0-9]{40}", path.name)
               and path.is_dir() and not path.is_symlink() and (path / INDEX).is_file()]
    for old in sorted(entries, key=lambda p: p.stat().st_mtime_ns, reverse=True)[2:]:
        shutil.rmtree(old)


def lookup(derived):
    sha = target_sha()
    if not re.fullmatch("[a-f0-9]{40}", sha):
        return None
    archived = history(derived) / sha
    for index, products in [(derived / INDEX, derived / "Build/Products"),
                            (archived / INDEX, archived / "Products")]:
        if index.is_symlink() or not index.is_file() or index.stat().st_size > 4096 or index.resolve() != index:
            continue
        previous = json.loads(index.read_text())
        if isinstance(previous, dict) and previous.get("sha") == sha:
            if previous == snapshot(derived, products):
                return products / previous["plan"]
            return None
    return None

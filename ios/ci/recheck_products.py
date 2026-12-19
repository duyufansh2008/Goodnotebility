"""One local simulator product index, consumed only by manual diagnostics."""
import hashlib
import json
import os
from pathlib import Path
import subprocess

from sim_products import digest, validate_products

INDEX = "diagnostic-products.json"


def compilation_cache(derived, free_system, free_storage):
    # The private Mac's preflight has already pinned Xcode and the physical
    # work volume. Keep the diagnostic CAS scoped to that Xcode and trust tier.
    if free_system < 24 or free_storage < 60:
        return []
    cache = derived.parent / "FocusedCompilationCache.noindex"
    if cache.is_symlink():
        return []
    cache.mkdir(exist_ok=True, mode=0o700)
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


def snapshot(derived):
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if sha != os.environ.get("GITHUB_SHA"):
        raise ValueError("not the workflow checkout")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--", ".", "../shared/tutor-prompts.json"], check=True)
    root = derived / "Build/Products"
    if root.resolve(strict=True) != root:
        raise ValueError("indirect products root")
    plan, = root.glob("*.xctestrun")
    if plan.is_symlink() or not plan.is_file():
        raise ValueError("missing plan")
    validate_products(root, plan)
    return {"sha": sha, "toolchain": str(derived), "plan": plan.name,
            "packages": digest(derived / "SourcePackages/workspace-state.json"),
            "products": product_digest(root)}


def remember(derived):
    # Only the job's existing DerivedData is retained. No second product copy.
    data = snapshot(derived)
    with (derived / INDEX).open("x") as out:
        json.dump(data, out)


def lookup(derived):
    index = derived / INDEX
    if index.is_symlink() or not index.is_file() or index.stat().st_size > 4096:
        return None
    previous = json.loads(index.read_text())
    if (isinstance(previous, dict) and previous.get("sha") == os.environ.get("GITHUB_SHA")
            and previous == snapshot(derived)):
        return derived / "Build/Products" / previous["plan"]
    return None

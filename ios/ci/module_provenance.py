"""Compare committed NoteOCR inputs across PRs. Read-only metadata; NEVER authorizes a restore."""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

MODULE = "ios/NoteOCR"
PROJECT = "ios/MilesWrite.xcodeproj/project.pbxproj"
LOCK = "ios/MilesWrite.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
LIMIT = 256 * 1024
SHA = r"[0-9a-f]{40}"
DIGEST = r"[0-9a-f]{64}"
ATTESTED = {
    "compiler_arguments_sha256", "compiler_dependency_graph_sha256",
    "toolchain_environment_sha256", "binary_inputs_sha256", "resolved_lock_sha256",
}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def distinct_pairs(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def load_json(raw):
    return json.loads(raw, object_pairs_hook=distinct_pairs)


def git(root, *args):
    # Inspect committed objects, not the index, working tree, replacement refs or a lazy network fetch.
    cmd = ["git", "--no-replace-objects", "-c", "protocol.allow=never", *args]
    with subprocess.Popen(cmd, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env={**os.environ, "GIT_NO_LAZY_FETCH": "1"}) as process:
        raw = process.stdout.read(LIMIT + 1)
        if len(raw) > LIMIT:
            process.kill()
            raise ValueError("Git metadata exceeds diagnostic limit")
        require(process.wait() == 0, "Git object unavailable locally")
        return raw


def inputs(root, revision):
    require(re.fullmatch(SHA, revision), "use a full 40-character commit SHA")
    require(git(root, "cat-file", "-t", revision) == b"commit\n", "expected a commit object")
    fields, missing = {}, []
    for label, path, mode in (("module_tree", MODULE, b"040000 tree"),
                              ("project", PROJECT, b"100644 blob"), ("lock", LOCK, b"100644 blob")):
        entry = git(root, "ls-tree", "-z", revision, "--", path)
        if not entry:
            missing.append(label + ":not_committed")
            continue
        metadata, name = entry.rstrip(b"\0").split(b"\t", 1)
        kind, oid = metadata.rsplit(b" ", 1)
        if kind != mode or name != path.encode():
            missing.append(label + ":unexpected_object")
            continue
        if label == "module_tree":
            rows = git(root, "ls-tree", "-rz", revision, "--", path).split(b"\0")
            if not all(row.startswith((b"100644 blob ", b"100755 blob ")) for row in rows if row):
                missing.append("module_tree:linked_input")
                continue
            if not any(row.endswith(b"\tios/NoteOCR/Package.swift") for row in rows):
                missing.append("module_tree:no_manifest")
                continue
        if label != "lock":
            fields[label] = oid.decode("ascii")
            continue
        raw = git(root, "cat-file", "blob", oid.decode("ascii"))
        lock = load_json(raw)
        # Bare project pins and the standalone Sherpa ZIP are NOT the resolved app graph.
        pins = lock.get("pins") if isinstance(lock, dict) and lock.get("version") in (2, 3) else None
        require(isinstance(pins, list) and 0 < len(pins) <= 512, "unsupported resolved lock")
        names = set()
        for pin in pins:
            require(isinstance(pin, dict), "invalid resolved pin")
            name, state = pin.get("identity"), pin.get("state")
            require(isinstance(name, str) and re.fullmatch(r"[a-z0-9._-]+", name)
                    and name not in names and isinstance(state, dict)
                    and isinstance(state.get("revision"), str) and re.fullmatch(SHA, state["revision"]),
                    "unresolved or duplicate package pin")
            names.add(name)
        if "onnxruntime-libs" not in names:
            # Recent projects bind the exact iOS binary in the committed module tree.
            manifest = git(root, "show", f"{revision}:{MODULE}/Package.swift")
            require(re.search(rb'\.binaryTarget\(\s*name: "OnnxruntimeIOS",\s*url: "https://github\.com/'
                              rb'csukuangfj/onnxruntime-libs/releases/download/v1\.28\.2/'
                              rb'onnxruntime-ios-static-xcframework-1\.28\.2\.xcframework\.zip",\s*'
                              rb'checksum: "2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"\s*\)',
                              manifest), "NoteOCR binary package is not pinned")
        fields["committed_lock_sha256"] = digest(raw)
    return fields, missing


def context(path, revision, fields):
    if path is None:
        return ["native_context:not_supplied"]
    require(path.is_file() and not path.is_symlink(), "native context must be a regular file")
    with path.open("rb") as file:
        raw = file.read(LIMIT + 1)
    require(len(raw) <= LIMIT, "native context exceeds diagnostic limit")
    data = load_json(raw)
    keys = ATTESTED | {"revision", "xcode_build", "sdk_build", "target_triple", "module", "configuration"}
    require(isinstance(data, dict) and set(data) == keys, "unsupported native context")
    require(data["revision"] == revision and data["module"] == "NoteOCR"
            and data["configuration"] == "Debug", "native context belongs to another revision or target")
    for name in ATTESTED:
        require(isinstance(data[name], str) and re.fullmatch(DIGEST, data[name]), "invalid context digest")
    for name in ("xcode_build", "sdk_build"):
        require(isinstance(data[name], str) and re.fullmatch(r"[A-Za-z0-9.]{3,32}", data[name]),
                "invalid Apple build identifier")
    require(isinstance(data["target_triple"], str) and re.fullmatch(
        r"(arm64|x86_64)-apple-ios[0-9]{1,2}(?:\.[0-9]{1,2}){0,2}-simulator", data["target_triple"]),
        "only an iOS Simulator target is supported")
    if data["resolved_lock_sha256"] != fields.get("committed_lock_sha256"):
        return ["native_context:resolved_lock_not_committed_or_mismatched"]
    fields.update({k: v for k, v in data.items() if k != "revision"})
    return []


def snapshot(root, revision, native_context):
    fields, missing = inputs(root, revision)
    missing += context(native_context, revision, fields)
    return fields, missing


def compare(root, base, head, base_context=None, head_context=None):
    left, left_missing = snapshot(root, base, base_context)
    right, right_missing = snapshot(root, head, head_context)
    changed = sorted(k for k in left.keys() | right.keys() if left.get(k) != right.get(k))
    result = {"schema": 1, "module": "NoteOCR", "base": base, "head": head,
              "missing": {"base": left_missing, "head": right_missing}, "changed": changed,
              "decision": "clean", "restore_allowed": False}
    if not (left_missing or right_missing or changed):
        result.update(decision="matching_candidate_only", diagnostic_key=digest(encode([1, left])))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for side in ("base", "head"):
        parser.add_argument("--" + side, required=True)
        parser.add_argument("--" + side + "-context", type=Path)
    args = parser.parse_args()
    try:
        report = compare(Path(__file__).resolve().parents[2], args.base, args.head,
                         args.base_context, args.head_context)
    except (ValueError, OSError, RecursionError) as exc:
        # Do not echo context contents, exception paths, raw arguments or URLs.
        reason = str(exc) if type(exc) is ValueError else "invalid or inaccessible diagnostic input"
        print(json.dumps({"decision": "clean", "restore_allowed": False, "error": reason}))
        return 2
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())

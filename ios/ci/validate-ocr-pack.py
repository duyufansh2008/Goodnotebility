"""Offline preflight for one staged Apple-hosted OCR pack. No downloads or writes."""
import argparse
import hashlib
import json
import re
import stat
import sys
from pathlib import Path


def require(ok, message):
    if not ok:
        raise ValueError(message)


def unique_keys(pairs):
    out = {}
    for key, value in pairs:
        require(key not in out, f"duplicate JSON key: {key}")
        out[key] = value
    return out


def app_pins():
    # Deliberately fail closed if the app's pinned definitions change shape; do not
    # copy a second set of file hashes into this release utility.
    src = Path(__file__).resolve().parents[1] / "MilesWrite/Search/SearchModel.swift"
    code = src.read_text().split("static func suite(_ model: SearchModel)", 1)[1].split("func verified(", 1)[0]
    pins = {}
    for names, size, digest in re.findall(
        r'SearchAsset\(name: ([^,\n]+), bytes: (\d+),\s*digest: "([a-f0-9]{64})"\)', code
    ):
        for name in re.findall(r'"([a-z.-]+)"', names):
            require(name not in pins, f"duplicate asset: {name}")
            pins[name] = int(size), digest
    require(set(pins) == {"small.json", "medium.json", "det.onnx", "medium-det.onnx", "small.onnx", "medium.onnx"},
            "review the app pin format before packaging")
    return pins


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="Apple package-tool JSON manifest, outside payload")
    parser.add_argument("payload", type=Path, help="isolated root containing search-v1/<filename> only")
    args = parser.parse_args()
    require(args.manifest.stat().st_size <= 16_384, "oversize manifest")
    manifest = json.loads(args.manifest.read_bytes(), object_pairs_hook=unique_keys)
    require(type(manifest) is dict and set(manifest) == {"assetPackID", "downloadPolicy", "platforms", "fileSelectors"},
            "unknown/missing manifest fields: review instead of widening selectors")
    require(manifest["downloadPolicy"] == {"onDemand": {}} and manifest["platforms"] == ["iOS"],
            "use only the iOS on-demand policy")
    pins = app_pins()
    ids = {"ocr-v1-" + n.replace(".", "-"): n for n in pins}
    name = ids.get(manifest["assetPackID"])
    require(name is not None, "unknown OCR pack ID")
    rel = "search-v1/" + name
    require(manifest["fileSelectors"] == [{"file": rel}], "use exactly one explicit file selector")
    root = args.payload
    require(root.is_dir() and not root.is_symlink(), "invalid staging root")
    require([p.name for p in root.iterdir()] == ["search-v1"], "staging root contains extra entries")
    folder = root / "search-v1"
    require(folder.is_dir() and not folder.is_symlink(), "invalid asset directory")
    require([p.name for p in folder.iterdir()] == [name], "unexpected payload entries")
    path = root / rel
    info = path.lstat()
    length, digest = pins[name]
    require(stat.S_ISREG(info.st_mode) and info.st_size == length, "not the pinned regular file/length")
    calculated = hashlib.sha256()
    with path.open("rb") as source:
        remaining = length
        while remaining:
            block = source.read(min(remaining, 256 * 1024))
            require(block, "truncated file")
            calculated.update(block)
            remaining -= len(block)
        require(not source.read(1), "trailing bytes")
    require(calculated.hexdigest() == digest, "content digest mismatch")
    print(f"{manifest['assetPackID']}: {length} pinned bytes; one iOS on-demand file")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, IndexError) as error:
        sys.exit(str(error))

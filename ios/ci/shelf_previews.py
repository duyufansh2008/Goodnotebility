"""Select only the named narrow-shelf screenshots from a successful home diagnostic."""
import json
from pathlib import Path
import re
import sys

METHOD = "HomeTests/testNarrowShelfKeepsBothCreationPathsReachable"
IMAGE = re.compile(r"SyntheticShelf-(compact|accessible)(?:[_. -].*)?")


def select(results):
    source = results / "attachments"
    images = {}
    for case in json.loads((source / "manifest.json").read_text()):
        if case.get("testIdentifier", "").removesuffix("()").removeprefix("MilesWriteUITests/") != METHOD:
            continue
        for entry in case["attachments"]:
            match = IMAGE.fullmatch(entry.get("suggestedHumanReadableName") or entry.get("name") or "")
            if not match:
                continue
            key = match.group(1)
            filename = entry["exportedFileName"]
            file = source / filename
            if (key in images or Path(filename).name != filename or file.is_symlink() or not file.is_file()
                    or file.stat().st_size > 5 * 1024 * 1024):
                raise ValueError("Unexpected narrow shelf attachment")
            data = file.read_bytes()
            if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("Expected PNG screenshot")
            images[key] = data
    if set(images) != {"compact", "accessible"}:
        raise ValueError("Expected both synthetic shelf screenshots")
    target = results / "shelf"
    target.mkdir()
    for key, data in images.items():
        (target / (key + ".png")).write_bytes(data)


if __name__ == "__main__":
    select(Path(sys.argv[1]))

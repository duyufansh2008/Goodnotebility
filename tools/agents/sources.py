"""Read committed snapshots only. Symbol and module edges are lexical hints, never test selectors."""
from collections import defaultdict
import json
from pathlib import PurePosixPath
import posixpath
import re
import subprocess

PRODUCTS = ("src/", "server/", "shared/", "tests/", "compat/", "ios/MilesWrite/",
            "ios/MilesWriteTests/", "ios/MilesWriteUITests/", "ios/StudyWidget/", "ios/TestPlans/")
SOURCE = (".swift", ".ts", ".tsx", ".js", ".mjs", ".svelte", ".py")
TYPE = re.compile(r"\b(class|actor|enum|struct|protocol|extension|interface|typealias)\s+(\w+)")
FUNCTION = re.compile(r"\b(?:func|function|def)\s+(\w+)|\b(init|deinit)\s*\(")
PROPERTY = re.compile(r"\b(?:var|let|const)\s+(\w+)")
IDENT = re.compile(r"\b[A-Za-z_]\w*")
IMPORT = re.compile(r"""\b(?:from\s*|import\s*\(?\s*)["'](\.[^"']+)["']""")
# Shared boundaries worth reviewing even when edits land in different files.
BOUNDARIES = {
    "笔记提交与恢复": {"withWriter", "publishFreshRecovery", "recoverySlot", "saveRevision", "saveInkSuffix",
                     "archiveAutosave", "commitJournal", "publishRecoveryCopy", "installSync",
                     "prepareSynchronousCheckpoint", "writeCheckpoint", "acceptSynchronousCheckpoint"},
    "工作区切换": {"workspaceLocked", "switchWorkspace", "accountGeneration", "validateAppleCredential"},
    "打开与退出笔记": {"NotebookOpeningSession", "NotebookDeskIdentity", "openingSession", "deskOpening",
                     "retireOpening", "ownsDeskWork"},
    "画布笔迹提交": {"canvasViewDrawingDidChange", "canvasViewDidEndUsingTool", "commitInk", "publishNative",
                   "publishNotebookEdit"},
    "同步基线": {"CloudCheckpoint", "CloudMerge", "DriveSync", "DriveChangeFeed", "DriveSyncScope",
               "DriveSyncRecords", "installSync"},
}


def git(*args):
    return subprocess.check_output(["git", *args], text=True)


def commit(ref):
    return git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").strip()


def category(path):
    if path.startswith("changes/") or path.endswith("CHANGELOG.md"):
        return "日志"
    if path.endswith((".xcstrings", ".strings", ".stringsdict")) or "/locales/" in path:
        return "文案"
    if path.startswith(("tests/", "ios/MilesWriteTests/", "ios/MilesWriteUITests/", "ios/TestPlans/")) or "/test_" in path:
        return "测试"
    if path.endswith((".pbxproj", ".xcscheme", ".xcconfig", ".yml")):
        return "工程"
    if path.endswith(SOURCE):
        return "源码"
    return "说明" if path.endswith(".md") else "资源"


def module(path):
    parts = path.split("/")
    depth = 3 if path.startswith("ios/MilesWrite/") else 2 if parts[0] in ("src", "ios", "tests") else 1
    return "/".join(parts[:min(depth, max(1, len(parts) - 1))])


def read_tree(sha, extensions=SOURCE):
    """One cat-file process, no checkout, symlink resolution or text filters."""
    blobs = {}
    for item in git("ls-tree", "-r", "-z", sha).split("\0"):
        if not item:
            continue
        meta, path = item.split("\t", 1)
        if (meta.startswith("100") and path.startswith(PRODUCTS) and path.endswith(extensions)
                and "/generated/" not in path and "/vendor/" not in path.lower()):
            blobs[path] = meta.split()[2]
    data = subprocess.check_output(["git", "cat-file", "--batch"],
                                   input="".join(oid + "\n" for oid in blobs.values()).encode())
    offset = 0
    for path in blobs:
        end = data.index(b"\n", offset)
        size = int(data[offset:end].split()[-1])
        offset = end + 1
        yield path, data[offset:offset + size].decode(errors="replace")
        offset += size + 1


def symbols(text):
    """Approximate enclosing types and functions by declaration indentation."""
    stack = []
    for number, line in enumerate(text.splitlines(), 1):
        code = line.split("//", 1)[0].rstrip()
        if not code:
            continue
        indent = len(code) - len(code.lstrip())
        while stack and indent <= stack[-1][0]:
            stack.pop()
        owner = next((name for _, kind, name in reversed(stack) if kind == "types"), "")
        kind, name = None, ""
        if match := TYPE.search(code):
            kind, name = "types", match[2]
        elif match := FUNCTION.search(code):
            kind, name = "symbols", match[1] or match[2]
        elif not any(entry[1] == "symbols" for entry in stack) and (match := PROPERTY.search(code)):
            kind, name = "state", match[1]
        if kind:
            stack.append((indent, kind, (owner + "." if owner else "") + name))
        yield number, stack, code


def inventory(files):
    owners, implementations, edges = defaultdict(set), defaultdict(set), defaultdict(set)
    large, tests = {}, 0
    for path, text in files.items():
        lines = len(text.splitlines())
        if lines >= 1000:
            large[path] = lines
        if category(path) == "测试":
            if path.endswith(".swift"):
                tests += len(re.findall(r"(?m)^\s*(?:@\w+\s+)*func test\w+\s*\(", text))
            continue
        for _, stack, code in symbols(text):
            if not stack:
                continue
            _, kind, name = stack[-1]
            if (match := TYPE.search(code)) and match[1] != "extension" and path.endswith(".swift"):
                owners[match[2]].add(module(path))
            if kind in ("types", "symbols") and (TYPE.search(code) or FUNCTION.search(code)):
                implementations[name].add(path)
    for path, text in files.items():
        if category(path) == "测试":
            continue
        origin = module(path)
        if path.endswith(".swift"):
            for ident in set(IDENT.findall(text)):
                candidates = owners.get(ident, set())
                if len(candidates) == 1:
                    for target in candidates - {origin}:
                        edges[origin, target].add(ident)
        else:
            for ref in IMPORT.findall(text):
                stem = posixpath.normpath(posixpath.join(posixpath.dirname(path), ref))
                for suffix in ("", *SOURCE, "/index.ts"):
                    target = stem + suffix
                    if target in files and module(target) != origin:
                        edges[origin, module(target)].add(target)
                        break
    return {"large_files": dict(sorted(large.items(), key=lambda x: (-x[1], x[0]))),
            "swift_test_declarations": tests,
            "dependencies": [{"from": a, "to": b, "examples": sorted(names)[:5],
                              "mutual": (b, a) in edges} for (a, b), names in sorted(edges.items())],
            "implementations": implementations}


def regions(before, after, path):
    patch = git("diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--unified=0",
                before, after, "--", ":(literal)" + path)
    affected = [[], []]
    for hunk in re.findall(r"(?m)^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", patch):
        for side in (0, 1):
            start, count = hunk[side * 2:side * 2 + 2]
            start, count = int(start), int(count or 1)
            if count:
                affected[side].append((start, start + count - 1))
    return affected


def diff(base, head):
    """Changed paths and line intervals are observed. Names and boundaries are inferred."""
    common = git("merge-base", base, head).strip()
    args = ("diff", "--no-ext-diff", "--no-textconv", "--no-renames")
    paths = git(*args, "--name-only", "-z", common, head, "--").split("\0")[:-1]
    hints = defaultdict(set)
    changed = {}
    for path in paths:
        if not path.endswith(SOURCE):
            continue
        affected = regions(common, head, path)
        changed[path] = affected[0]
        for sha, ranges in zip((common, head), affected):
            if not ranges:
                continue
            for line, stack, code in symbols(git("show", sha + ":" + path)):
                if not any(lo <= line <= hi for lo, hi in ranges):
                    continue
                for _, kind, name in stack:
                    hints[kind].add(name)
                owner = next((name for _, kind, name in reversed(stack) if kind == "types"), None)
                if owner:
                    for prop in re.findall(r"\bself\.(\w+)\s*=(?!=)", code):
                        hints["state"].add(owner + "." + prop)
                names = set(IDENT.findall(code))
                # A body-only edit keeps the declaration outside the diff hunk.
                names.update(name.rsplit(".", 1)[-1] for _, _, name in stack)
                hints["transactions"].update(key for key, tokens in BOUNDARIES.items() if tokens & names)
    return {"base": common, "head": head, "files": paths, "regions": changed,
            **{k: sorted(v) for k, v in hints.items()}}


def swift_members(text):
    """Identify direct members in the repository's four-space Swift style."""
    owner = member = None
    for number, line in enumerate(text.splitlines(), 1):
        code = line.strip()
        if not code or code.startswith(("//", "#")) or code == "}":
            continue
        indent = len(line) - len(line.lstrip())
        if indent == 0:
            match = re.search(r"\b(?:class|actor|enum|struct|extension)\s+([\w.]+)", code)
            owner = match[1] if match else None
            member = None
        elif indent <= 4:
            match = re.search(r"\b(func|var|let)\s+(\w+)", code) if owner and indent == 4 else None
            member = (owner, match[1], match[2]) if match else None
            if not match and code.startswith("@"):
                continue
        yield number, member


def locations(sha):
    """Use target-local owner names. Keep every candidate path for ambiguous declarations."""
    index = defaultdict(set)
    for path, text in read_tree(sha, (".swift", ".xcstrings")):
        target = "/".join(path.split("/")[:2])
        if path.endswith(".swift"):
            for _, key in swift_members(text):
                if key:
                    index[target, key].add(path)
        else:
            for key in json.loads(text)["strings"]:
                index[target, key].add(path)
    return index


def affected_members(before, after, path):
    if path.endswith(".xcstrings"):
        def table(ref):
            if not git("ls-tree", ref, "--", ":(literal)" + path):
                return {}  # new or deleted file
            return json.loads(git("show", ref + ":" + path))["strings"]
        old, new = table(before), table(after)
        return {k for k in old.keys() | new.keys() if old.get(k) != new.get(k)}

    names = set()
    for ref, ranges in zip((before, after), regions(before, after, path)):
        if ranges:
            for n, key in swift_members(git("show", ref + ":" + path)):
                if any(lo <= n <= hi for lo, hi in ranges):
                    names.add(key)
    return names


def project_path(before, after, path, old, new):
    target = "/".join(path.split("/")[:2])
    destinations, unknown = set(), 0
    for key in affected_members(before, after, path) or {None}:
        match = new.get((target, key), set())
        if key is None or old.get((target, key)) != {path} or len(match) != 1:
            unknown += 1
            destinations.add(path)
        else:
            destinations.update(match)
    return sorted(destinations), unknown


def github(query, *fields):
    """Only used on explicit opt-in. All callers use fixed read-only GraphQL queries."""
    result = subprocess.check_output(["gh", "api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}",
                                      "-f", "query=" + query, *fields], text=True)
    return json.loads(result)["data"]["repository"]

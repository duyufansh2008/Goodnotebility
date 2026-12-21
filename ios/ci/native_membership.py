"""Read explicit and synchronized Xcode source ownership, not Swift's compiler dependency graph."""
import plistlib
import re
import subprocess
from xml.parsers.expat import ExpatError

PROJECT = "ios/MilesWrite.xcodeproj/project.pbxproj"
DEPENDENCIES = {"MilesWrite": {"StudyWidget"}, "StudyWidget": set(),
                "MilesWriteTests": {"MilesWrite"}, "MilesWriteUITests": {"MilesWrite"}}
PHASES = {"PBXSourcesBuildPhase", "PBXFrameworksBuildPhase", "PBXResourcesBuildPhase",
          "PBXCopyFilesBuildPhase"}


def require(ok):
    if not ok:
        raise ValueError("unreviewed Xcode source membership")


SYNC_TARGETS = {"MilesWrite", "MilesWriteTests", "MilesWriteUITests"}


def source_owners(project, files=(), *, guides=()):
    objects = project["objects"]

    def node(key, kind):
        item = objects[key]
        require(item["isa"] == kind)
        return item

    def refs(ids, allow_empty=True):
        require(isinstance(ids, list) and (allow_empty or bool(ids))
                and len(set(ids)) == len(ids))
        return ids

    def path_parts(value):
        require(isinstance(value, str))
        parts = value.split("/")
        require(all(part not in (".", "..") and re.fullmatch(r"[A-Za-z0-9_. -]+", part)
                    for part in parts))
        return tuple(parts)

    def configs(owner):
        entries = node(owner["buildConfigurationList"], "XCConfigurationList")["buildConfigurations"]
        for key in refs(entries, False):
            config = node(key, "XCBuildConfiguration")
            # External configurations or path inclusion/exclusion need native evaluation.
            require(not any(key.startswith("baseConfiguration") for key in config))
            require(not any(key.split("[", 1)[0] in
                            {"EXCLUDED_SOURCE_FILE_NAMES", "INCLUDED_SOURCE_FILE_NAMES"}
                            for key in config["buildSettings"]))

    project = node(project["rootObject"], "PBXProject")
    configs(project)
    targets = {key: node(key, "PBXNativeTarget") for key in refs(project["targets"], False)}
    require(len(targets) == len(DEPENDENCIES)
            and set(t["name"] for t in targets.values()) == set(DEPENDENCIES))

    paths, visited, folders = {}, set(), {}

    def walk(key, parent):
        require(key not in visited)
        visited.add(key)
        item = objects[key]
        if item["isa"] == "PBXGroup":
            require(item["sourceTree"] == "<group>")
            path = parent + (path_parts(item["path"]) if "path" in item else ())
            for child in refs(item["children"]):
                walk(child, path)
        elif item["isa"] == "PBXFileSystemSynchronizedRootGroup":
            # Interpret only the reviewed direct, single-target folders. In
            # particular no type overrides or nested synchronized roots.
            require(parent == ("ios",) and item["sourceTree"] == "<group>"
                    and set(item) == {"isa", "path", "sourceTree", "exceptions"}
                    and item["path"] in SYNC_TARGETS)
            folders[key] = item
        elif item["isa"] == "PBXFileReference":
            # Non-Swift references can point at shared/generated resources
            # outside ios. A non-Swift entry in Sources cannot resolve below.
            if not item["path"].endswith(".swift"):
                return
            require(item["sourceTree"] == "<group>")
            paths[key] = "/".join(parent + path_parts(item["path"]))
        else:
            require(False)

    walk(project["mainGroup"], ("ios",))
    owners = {}
    if folders or guides:
        require(len(folders) == len(SYNC_TARGETS))
    unused_guides = set(guides)
    for target_id, target in targets.items():
        name = target["name"]
        configs(target)
        require(not target.get("buildRules"))
        deps = [targets[node(key, "PBXTargetDependency")["target"]]["name"]
                for key in refs(target["dependencies"])]
        require(set(deps) == DEPENDENCIES[name] and len(set(deps)) == len(deps))
        phases = [objects[key] for key in refs(target["buildPhases"], False)]
        require(all(phase["isa"] in PHASES for phase in phases))
        if guides:
            # A synchronized exception alone cannot rule out an explicit copy
            # (including a reference to an entire directory) in another phase.
            for phase in phases:
                if phase["isa"] in {"PBXResourcesBuildPhase", "PBXCopyFilesBuildPhase"}:
                    for key in refs(phase["files"]):
                        ref = node(node(key, "PBXBuildFile")["fileRef"], "PBXFileReference")
                        require(ref["path"] in {"../shared/tutor-prompts.json", "Localizable.xcstrings",
                                                "StudyWidget.appex"})
        sources, = [phase for phase in phases if phase["isa"] == "PBXSourcesBuildPhase"]
        synced = refs(target.get("fileSystemSynchronizedGroups", []))
        if folders and name in SYNC_TARGETS:
            require(len(synced) == 1 and synced[0] in folders and sources["files"] == [])
            folder = folders[synced[0]]
            require(folder["path"] == name)
            exception_id, = refs(folder["exceptions"], False)
            exception = node(exception_id, "PBXFileSystemSynchronizedBuildFileExceptionSet")
            require(set(exception) == {"isa", "target", "membershipExceptions"}
                    and exception["target"] == target_id)
            excluded = set(refs(exception["membershipExceptions"]))
            required = {"Info.plist", "MilesWrite.entitlements"} if name == "MilesWrite" else set()
            require(required <= excluded)
            for entry in excluded - required:
                require(path_parts(entry)[-1] == "AGENTS.md")
            prefix = f"ios/{name}/"
            for path in files:
                if not path.startswith(prefix):
                    continue
                relative = path[len(prefix):]
                if relative.endswith(".md"):
                    require(relative in excluded)
                    unused_guides.discard(path)
                if path.endswith(".swift"):
                    parts = path_parts(relative)
                    require(all(re.fullmatch(r"[A-Za-z0-9_ -]+", part)
                                for part in parts[:-1]) and not parts[-1].startswith("."))
                    require(path not in owners)
                    owners[path] = {name}
            require(any(path.startswith(prefix) for path in owners))
            continue
        require(not synced)
        for key in refs(sources["files"], False):
            item = node(key, "PBXBuildFile")
            require(set(item) == {"isa", "fileRef"})  # No per-platform filters/settings.
            path = paths[item["fileRef"]]
            require(path.endswith(".swift"))
            owner_set = owners.setdefault(path, set())
            require(name not in owner_set)
            owner_set.add(name)
    require(len({path.casefold() for path in owners}) == len(owners))
    require(not unused_guides)
    return owners


def owns(root, git, revision, expected, *, guides=()):
    """Check exact revision blobs, independent of uncommitted/untracked disk files."""
    paths = [PROJECT, *(f"ios/{target}" for target in sorted(DEPENDENCIES))]
    try:
        require(re.fullmatch(r"[a-f0-9]{40}", revision))
        rows = git(root, "ls-tree", "-rz", revision, "--", *paths).split(b"\0")
        valid = set()
        for row in rows:
            if row:
                info, path = row.split(b"\t", 1)
                require(re.fullmatch(rb"100644 blob [a-f0-9]{40}", info))
                valid.add(path.decode("utf-8"))
        require(PROJECT in valid and set(expected) <= valid)
        raw = git(root, "show", f"{revision}:{PROJECT}")
        require(len(raw) <= 1024 * 1024)
        # The system plist parser already understands the Xcode OpenStep format.
        # No scheme loading, package resolution, SDK access or compiler invocation.
        xml = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", "-"],
                                      input=raw, stderr=subprocess.DEVNULL, timeout=5)
        owners = source_owners(plistlib.loads(xml), valid, guides=guides)
        return all(owners.get(path) == {target} for path, target in expected.items())
    except (KeyError, TypeError, ValueError, OverflowError, RecursionError, OSError,
            plistlib.InvalidFileException, ExpatError, subprocess.SubprocessError):
        # Unavailable project/format/parser or unknown membership: full offline lane.
        return False

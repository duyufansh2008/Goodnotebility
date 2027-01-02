"""Prove low-impact changes from two Git trees without loading Xcode or starting an iPad."""
import json
import plistlib
import re
import subprocess
from xml.etree import ElementTree as ET
from xml.parsers.expat import ExpatError

PROJECT = "ios/MilesWrite.xcodeproj/project.pbxproj"
SCHEMES = {f"ios/MilesWrite.xcodeproj/xcshareddata/xcschemes/{name}.xcscheme"
           for name in ("MilesWrite", "MilesWriteFocused")}
CATALOG = re.compile(r"ios/(MilesWrite|StudyWidget)/[A-Za-z0-9_]+\.xcstrings")


def project_contract(raw):
    xml = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", "-"],
                                  input=raw, stderr=subprocess.DEVNULL, timeout=5)
    project = plistlib.loads(xml)
    objects = project["objects"]
    root = objects[project["rootObject"]]
    if root["isa"] != "PBXProject":
        raise ValueError("unexpected project type")
    for key in ("LastUpgradeCheck", "BuildIndependentTargetsInParallel"):
        root["attributes"].pop(key, None)
    # Xcode's recommended project-wide settings still need a real device build.
    configs = objects[root["buildConfigurationList"]]["buildConfigurations"]
    for key in configs:
        settings = objects[key]["buildSettings"]
        for flag in ("CLANG_ANALYZER_LOCALIZABILITY_NONLOCALIZED", "STRING_CATALOG_GENERATE_SYMBOLS",
                     "DEAD_CODE_STRIPPING"):
            if settings.get(flag) == "YES":
                settings.pop(flag)
    for obj in objects.values():
        if obj["isa"] == "PBXGroup" and obj.get("name") == obj.get("path"):
            obj.pop("name", None)
        elif obj["isa"] == "PBXCopyFilesBuildPhase":
            obj.pop("name", None)
        elif obj["isa"] == "XCBuildConfiguration":
            settings = obj["buildSettings"]
            paths = settings.get("LD_RUNPATH_SEARCH_PATHS")
            if isinstance(paths, str) and re.fullmatch(r"[a-zA-Z0-9_@/$(). -]+", paths):
                settings["LD_RUNPATH_SEARCH_PATHS"] = paths.split()
    return project


def scheme_contract(raw):
    root = ET.fromstring(raw)
    if root.tag != "Scheme" or root.find("TestAction") is None or root.find("BuildAction") is None:
        raise ValueError("missing build or test action")
    for key in ("LastUpgradeVersion", "version"):
        root.attrib.pop(key, None)
    for action in list(root):
        # Xcode adds empty IDE actions when it saves a test-only scheme.
        if action.tag in {"LaunchAction", "ProfileAction", "AnalyzeAction", "ArchiveAction"} and not len(action):
            root.remove(action)
    return ET.canonicalize(ET.tostring(root), strip_text=True)


def required_checks(git, base, sha, paths):
    """Return None unless every file is an ordinary, recognized, low-impact edit."""
    if not paths or not all(p == PROJECT or p in SCHEMES or CATALOG.fullmatch(p) for p in paths):
        return None
    lanes = set()
    try:
        for revision in (base, sha):
            if not re.fullmatch("[0-9a-f]{40}", revision):
                return None
            rows = git("ls-tree", "-rz", revision, "--", *paths).split(b"\0")
            if sorted(r.split(b"\t", 1)[1].decode() for r in rows if r.startswith(b"100644 blob ")) != sorted(paths):
                return None
        for path in paths:
            old, new = (git("show", f"{r}:{path}") for r in (base, sha))
            if CATALOG.fullmatch(path):
                # The mandatory catalogs.py step verifies languages and format arguments.
                first, last = json.loads(old), json.loads(new)
                before, after = first.pop("strings"), last.pop("strings")
                if first != last or not before.keys() <= after.keys():
                    return None
                lanes.add("shared")
                if before.keys() != after.keys():
                    lanes.add("device")
            else:
                contract = project_contract if path == PROJECT else scheme_contract
                if contract(old) != contract(new):
                    return None
                lanes.update(("ci", "device"))
    except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError, OverflowError,
            RecursionError, ET.ParseError, ExpatError, plistlib.InvalidFileException, subprocess.SubprocessError):
        return None
    return lanes

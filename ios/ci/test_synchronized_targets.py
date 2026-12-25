"""Check the actual application and both XCTest targets, including negative cases."""
from copy import deepcopy
from pathlib import Path
import plistlib
import subprocess
import unittest
from xml.etree import ElementTree as ET

import native_membership as membership
from pr_tests import git


class SynchronizedTargets(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        root = Path(__file__).resolve().parents[2]
        cls.revision = git(root, "rev-parse", "HEAD").decode().strip()
        paths = [f"ios/{target}" for target in membership.DEPENDENCIES]
        cls.paths = set(git(root, "ls-tree", "-rz", "--name-only", cls.revision,
                            "--", *paths).decode().strip("\0").split("\0"))
        raw = git(root, "show", f"{cls.revision}:{membership.PROJECT}")
        cls.project = plistlib.loads(subprocess.check_output(
            ["plutil", "-convert", "xml1", "-o", "-", "-"], input=raw))

    def test_every_swift_source_has_exactly_one_owner(self):
        self.assertEqual(membership.source_owners(self.project, self.paths), {
            path: {path.split("/")[1]} for path in self.paths if path.endswith(".swift")})

    def test_default_scheme_runs_both_test_targets_without_hidden_filters(self):
        # Only the default scheme runs test.sh's selectors. MilesWriteFocused
        # has its own six intentionally filtered plans in check-test-plans.py.
        root = Path(__file__).resolve().parents[2]
        path = "ios/MilesWrite.xcodeproj/xcshareddata/xcschemes/MilesWrite.xcscheme"
        scheme = ET.fromstring(git(root, "show", f"{self.revision}:{path}"))
        objects = self.project["objects"]
        targets = {objects[key]["name"]: key for key in objects[self.project["rootObject"]]["targets"]}
        expected = [(name, targets[name]) for name in ("MilesWriteTests", "MilesWriteUITests")]
        action, = scheme.findall("TestAction")
        self.assertIsNone(action.find("TestPlans"))
        actual = []
        for testable in action.findall("./Testables/TestableReference"):
            ref, = testable.findall("BuildableReference")
            name = ref.get("BlueprintName")
            with self.subTest(target=name):
                self.assertEqual(ref.get("ReferencedContainer"), "container:MilesWrite.xcodeproj")
                self.assertEqual(testable.get("skipped"), "NO")
                self.assertIsNone(testable.find("SelectedTests"))
                self.assertFalse(testable.findall("SkippedTests/*"))
            actual.append((name, ref.get("BlueprintIdentifier")))
        self.assertCountEqual(actual, expected)

    def test_new_sources_and_notes(self):
        path = "ios/MilesWriteTests/Examples/StorageTests.swift"
        owners = membership.source_owners(self.project, self.paths | {path})
        self.assertEqual(owners[path], {"MilesWriteTests"})
        with self.assertRaises(ValueError):
            membership.source_owners(self.project, self.paths | {"ios/MilesWrite/Extra/AGENTS.md"})

    def test_excluded_guides_must_be_present_and_belong_to_synchronized_roots(self):
        guides = {"ios/MilesWrite/Canvas/AGENTS.md", "ios/MilesWriteTests/AGENTS.md"}
        membership.source_owners(self.project, self.paths | guides, guides=guides)
        for path in ("ios/MilesWrite/Ink/AGENTS.md", "ios/StudyWidget/AGENTS.md"):
            with self.assertRaises(ValueError):
                membership.source_owners(self.project, self.paths - {path}, guides=[path])

    def test_explicit_copy_can_reintroduce_an_excluded_guide(self):
        guide = "ios/MilesWrite/Canvas/AGENTS.md"
        for path in ("MilesWrite/Canvas/AGENTS.md", "MilesWrite/Canvas"):
            obj = deepcopy(self.project)
            ref = next(entry for entry in obj["objects"].values()
                       if entry.get("path") == "../shared/tutor-prompts.json")
            ref["path"] = path
            with self.assertRaises(ValueError):
                membership.source_owners(obj, self.paths | {guide}, guides=[guide])

    def test_ambiguous_membership_rejected(self):
        for kind, field, replacement in (
            ("PBXFileSystemSynchronizedRootGroup", "explicitFileTypes", {"Bad.swift": "text"}),
            ("PBXFileSystemSynchronizedBuildFileExceptionSet", "target", "Other"),
            ("PBXFileSystemSynchronizedBuildFileExceptionSet", "membershipExceptions", ["Code.swift"]),
            ("PBXNativeTarget", "fileSystemSynchronizedGroups", []),
        ):
            with self.subTest(field=field):
                obj = deepcopy(self.project)
                target = next(entry for entry in obj["objects"].values()
                              if entry["isa"] == kind and
                              (kind != "PBXNativeTarget" or entry["name"] == "MilesWrite"))
                target[field] = replacement
                with self.assertRaises(ValueError):
                    membership.source_owners(obj, self.paths)

"""Check the actual application and both XCTest targets, including negative cases."""
from copy import deepcopy
from pathlib import Path
import plistlib
import subprocess
import unittest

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

    def test_new_sources_and_notes(self):
        path = "ios/MilesWriteTests/Examples/StorageTests.swift"
        owners = membership.source_owners(self.project, self.paths | {path})
        self.assertEqual(owners[path], {"MilesWriteTests"})
        with self.assertRaises(ValueError):
            membership.source_owners(self.project, self.paths | {"ios/MilesWrite/Extra/AGENTS.md"})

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

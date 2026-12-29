"""Synthetic property lists only. No app, signing material or Xcode."""
from contextlib import chdir
import hashlib
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import unsigned_manifest as manifest


class UnsignedEvidence(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.head = "a" * 40
        self.ref = "refs/tags/ios-v1.2.3-rc.1"
        self.env = dict(GITHUB_SHA=self.head, GITHUB_REF=self.ref, GITHUB_EVENT_NAME="push",
                        GITHUB_RUN_NUMBER="123", GITHUB_RUN_ID="42", GITHUB_RUN_ATTEMPT="2")
        self.fixture()

    def fixture(self, source=None, widget="1.2.3"):
        path = self.root / manifest.IPA
        with zipfile.ZipFile(path, "w") as archive:
            for directory in (manifest.APP, manifest.WIDGET):
                main = directory == manifest.APP
                data = dict(CFBundleIdentifier="bar.miles.MilesWrite" + ("" if main else ".StudyWidget"),
                            CFBundleVersion="123", CFBundleShortVersionString="1.2.3" if main else widget,
                            DTPlatformName="iphoneos", GoodnotebilitySourceRevision=source or self.head)
                archive.writestr(directory + "Info.plist", plistlib.dumps(data))
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        (self.root / (manifest.IPA + ".sha256")).write_text(f"{digest}  {manifest.IPA}\n")

    def test_tag_and_manual_branch(self):
        record = manifest.evidence(self.root, self.env, self.head)
        self.assertEqual((record["version"], record["run"], record["attempt"]), ("1.2.3", 42, 2))
        manifest.check_tag(record, f"{self.head} {self.ref}")
        manifest.check_tag(record, f"{'b'*40} {self.ref}\n{self.head} {self.ref}^{{}}")
        manual = dict(self.env, GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/main")
        branch = manifest.evidence(self.root, manual, self.head)
        for value, refs in [(branch, f"{self.head} refs/heads/main"), (record, ""), (record, f"{'b'*40} {self.ref}")]:
            with self.assertRaises(ValueError):
                manifest.check_tag(value, refs)

    def test_workflow_records_then_rechecks_the_same_attempt(self):
        build = self.root / "ios/build"
        build.mkdir(parents=True)
        for name in (manifest.IPA, manifest.IPA + ".sha256"):
            (self.root / name).rename(build / name)
        with (patch.dict(os.environ, self.env),
              patch.object(manifest.subprocess, "check_output",
                           side_effect=[self.head, self.head, f"{self.head} {self.ref}", self.head]) as git):
            with chdir(self.root):
                manifest.main("record")
            # The release job downloads the three files into its working directory.
            with chdir(build):
                manifest.main("verify")
                self.assertEqual(git.call_args.args[0], ["git", "ls-remote", "--tags", "origin",
                                                         self.ref, self.ref + "^{}"])
                os.environ["GITHUB_RUN_ATTEMPT"] = "3"
                with self.assertRaisesRegex(ValueError, "artifact metadata differs"):
                    manifest.main("verify")
                self.assertEqual(git.call_count, 4)

    def test_never_publish_mismatched_product(self):
        for change in (dict(GITHUB_REF="refs/tags/ios-v1.2.4"), dict(GITHUB_RUN_NUMBER="124"),
                       dict(GITHUB_EVENT_NAME="pull_request"), dict(GITHUB_SHA="b"*40)):
            with self.assertRaises(ValueError):
                manifest.evidence(self.root, dict(self.env, **change), self.head)
        for opts in [dict(source="b"*40), dict(widget="1.2.4")]:
            self.fixture(**opts)
            with self.assertRaises(ValueError):
                manifest.evidence(self.root, self.env, self.head)
        self.fixture()
        (self.root / manifest.IPA).write_bytes(b"different")
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            manifest.evidence(self.root, self.env, self.head)

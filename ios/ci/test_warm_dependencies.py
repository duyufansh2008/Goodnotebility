import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import warm_dependencies as warm


class DependencyJobs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve() / "review/Xcode-27C47"
        self.root.mkdir(parents=True)
        self.state = self.root / "simulator/DerivedData/SourcePackages"
        self.stamp = self.state.parent / "verified-package-inputs"
        self.project = self.root / "test.xcodeproj"
        self.project.mkdir()
        self.lock = self.project / "Package.resolved"
        self.revision = "a" * 40
        (self.project / "project.pbxproj").write_text(
            'repositoryURL = "https://github.com/google/GoogleSignIn-iOS.git";\n'
            'requirement = { kind = revision; revision = ' + self.revision + '; };')
        for mock in [patch.object(warm, "PROJECT", self.project), patch.object(warm, "LOCK", self.lock),
                     patch.object(warm, "package_key", return_value="inputs"), patch.object(warm, "report"),
                     patch.dict(os.environ, MILES_PACKAGE_CACHE_PATH=str(self.root / "packages"))]:
            mock.start()
            self.addCleanup(mock.stop)

    @patch.object(warm, "free_space", return_value=(32, 90))
    def test_only_review_uses_branch_slots(self, space):
        self.assertEqual(len(list(warm.locations(self.root))), 5)
        self.assertEqual(len(list(warm.locations(self.root.parents[1] / "main/Xcode-27C47"))), 1)
        space.return_value = (32, 89)
        self.assertEqual(list(warm.locations(self.root))[0][1], self.state.parent)
        self.assertEqual(len(list(warm.locations(self.root))), 1)

    @patch.object(warm, "free_space", return_value=(32, 40))
    @patch.object(warm, "download")
    @patch.object(subprocess, "check_output")
    def test_publish_only_after_resolving_and_checking_checkout(self, git, command, space):
        (self.state / "checkouts/GoogleSignIn-iOS").mkdir(parents=True)
        (self.state / "workspace-state.json").write_text('{"version": 6}')
        self.lock.write_text(json.dumps({"pins": [{"identity": "googlesignin-ios",
                                                   "state": {"revision": self.revision}}]}))
        git.return_value = self.revision
        warm.warm(self.root)
        args = command.call_args.args[0]
        self.assertEqual(args[:2], ["xcodebuild", "-resolvePackageDependencies"])
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", args)
        self.assertEqual(self.stamp.read_text(), "inputs")
        git.return_value = "b" * 40
        with self.assertRaisesRegex(ValueError, "wrong checkout"):
            warm.warm(self.root)
        self.assertFalse(self.stamp.exists())
        self.stamp.write_text("previous")
        command.side_effect = subprocess.TimeoutExpired("xcodebuild", 1)
        with self.assertRaises(subprocess.TimeoutExpired):
            warm.warm(self.root)
        self.assertFalse(self.stamp.exists())

    @patch.object(warm, "download")
    def test_indirect_dependency_path_is_rejected(self, fetch):
        (self.root / "simulator").symlink_to(self.root.parent)
        with self.assertRaisesRegex(ValueError, "indirect"):
            warm.warm(self.root)
        fetch.assert_not_called()

    @patch.object(warm.time, "sleep")
    @patch.object(subprocess, "run")
    def test_only_transport_failure_retries_once(self, run, sleep):
        for failure, count in [(b"Failed to connect", 2), (b"invalid revision", 1)]:
            def fail(args, stdout, **kwargs):
                stdout.write(failure)
                return subprocess.CompletedProcess(args, 1)
            run.side_effect = fail
            run.reset_mock()
            with self.assertRaises(subprocess.CalledProcessError):
                warm.download(["pod", "install"])
            self.assertEqual(run.call_count, count)
        sleep.assert_called_once()

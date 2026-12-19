import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import cached_xcodebuild as driver


class CachedBuild(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.derived = Path(tmp.name)
        self.args = ["test", "-derivedDataPath", str(self.derived)]
        self.stamp = self.derived / "verified-package-inputs"
        self.state = self.derived / "SourcePackages/workspace-state.json"
        self.state.parent.mkdir()
        self.state.touch()
        for target in ("subprocess.Popen", "package_key", "shutil.disk_usage"):
            mock = patch("cached_xcodebuild." + target)
            setattr(self, target.split(".")[-1], mock.start())
            self.addCleanup(mock.stop)
        self.package_key.return_value = "manifest-a"
        self.child = self.Popen.return_value.__enter__.return_value
        self.child.wait.return_value = 0

    def test_warm_build_still_executes_tests_and_invalidates_on_failure(self):
        for warm in (False, True):
            self.assertEqual(driver.run(self.args), 0)
            command = self.Popen.call_args.args[0]
            self.assertEqual(command[:2], ["xcodebuild", "test"])
            self.assertEqual("-skipPackageUpdates" in command, warm)
        self.package_key.return_value = "manifest-b"
        self.child.wait.return_value = 65
        self.assertEqual(driver.run(self.args), 65)
        self.assertNotIn("-skipPackageUpdates", self.Popen.call_args.args[0])
        self.assertFalse(self.stamp.exists())
        self.state.unlink()
        self.stamp.write_text("manifest-b")
        driver.run(self.args)
        self.assertNotIn("-skipPackageUpdates", self.Popen.call_args.args[0])

    def test_low_space_stops_only_our_build(self):
        for free in ((9, 30), (20, 7)):
            self.disk_usage.side_effect = [SimpleNamespace(free=n * driver.GIB) for n in free]
            self.child.wait.side_effect = [subprocess.TimeoutExpired("xcodebuild", 10), 0]
            self.assertEqual(driver.run(self.args), 1)
            self.assertFalse(self.stamp.exists())
        self.assertEqual(self.child.terminate.call_count, 2)

import os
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
        summary = patch.dict(os.environ, GITHUB_STEP_SUMMARY=str(self.derived / "summary"))
        summary.start()
        self.addCleanup(summary.stop)
        for target in ("subprocess.Popen", "subprocess.check_output", "package_key", "shutil.disk_usage"):
            mock = patch("cached_xcodebuild." + target)
            setattr(self, target.split(".")[-1], mock.start())
            self.addCleanup(mock.stop)
        self.package_key.return_value = "manifest-a"
        self.check_output.return_value = "10\n17179869184\n"
        self.disk_usage.return_value = SimpleNamespace(free=40 * driver.GIB)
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

    @patch("builtins.print")
    def test_low_space_stops_only_our_build(self, output):
        for free in ((9, 30), (20, 7)):
            self.disk_usage.side_effect = [SimpleNamespace(free=n * driver.GIB) for n in (30, 30, 30, 30, *free)]
            self.child.wait.side_effect = [subprocess.TimeoutExpired("xcodebuild", 10), 0]
            self.assertEqual(driver.run(self.args), 1)
            self.assertFalse(self.stamp.exists())
        self.assertEqual(self.child.terminate.call_count, 2)
        self.assertTrue(any(call.args[0].startswith("::error::") for call in output.call_args_list))

    def test_concurrency_is_bounded_by_the_host_and_both_volumes(self):
        self.assertEqual(driver.compile_jobs(10, 16, 16, 24), 5)
        self.assertEqual(driver.compile_jobs(24, 96, 100, 100), 5)
        for limits in [(4, 16, 20, 30), (10, 16, 15, 30), (10, 16, 20, 23)]:
            self.assertEqual(driver.compile_jobs(*limits), 4)

    @patch.dict(os.environ, MILES_UI_PAIR="true")
    @patch("recheck_products.remember")
    @patch("recheck_pair.attempt")
    def test_regular_pair_only_falls_back_before_execution(self, attempt, remember):
        filters = ("-only-testing:MilesWriteUITests/WritingTests", "-skip-testing:live")
        for status in (0, 65, None):
            attempt.return_value = status
            self.Popen.reset_mock()
            self.assertEqual(driver.simulator("primary", self.derived, "result.xcresult", *filters), status or 0)
            self.assertEqual(attempt.call_args.args[-1], filters)
            commands = [call.args[0] for call in self.Popen.call_args_list]
            self.assertEqual(sum(cmd[1] == "build-for-testing" for cmd in commands), 1)
            self.assertEqual(sum(cmd[1] == "test-without-building" for cmd in commands), int(status is None))
            if status is None:
                self.assertEqual(tuple(commands[-1][-len(filters):]), filters)
        remember.assert_called_once()

    def test_owned_simulator_prewarms_and_reuses_one_build_for_all_selectors(self):
        selectors = ["-only-testing:MilesWriteTests/BoardTests",
                     "-only-testing:MilesWriteUITests/HomeTests", "-skip-testing:live"]
        self.assertEqual(driver.simulator("owned", self.derived, "fresh.xcresult", *selectors), 0)
        boot, build, ready, run = [call.args[0] for call in self.Popen.call_args_list]
        self.assertEqual(boot, ["xcrun", "simctl", "boot", "owned"])
        self.assertEqual(ready, ["xcrun", "simctl", "bootstatus", "owned"])
        self.assertEqual(build[:2], ["xcodebuild", "build-for-testing"])
        self.assertEqual(run[:2], ["xcodebuild", "test-without-building"])
        for flag in ["-scheme", "-project", "-derivedDataPath", "-configuration", "-destination"]:
            self.assertEqual(build[build.index(flag) + 1], run[run.index(flag) + 1])
        self.assertNotIn("-resultBundlePath", build)
        self.assertFalse(set(build) & set(selectors))
        self.assertEqual(run[run.index("-resultBundlePath") + 1], "fresh.xcresult")
        self.assertEqual(run[run.index("-parallel-testing-enabled") + 1], "NO")
        self.assertEqual(run[-len(selectors):], selectors)

    def test_no_retries_or_testing_after_a_failed_phase(self):
        for index in range(4):
            self.Popen.reset_mock()
            self.stamp.unlink(missing_ok=True)
            self.child.wait.side_effect = [0] * index + [65]
            self.assertEqual(driver.simulator("owned", self.derived, "new.xcresult"), 65)
            self.assertEqual(self.Popen.call_count, index + 1)
            self.assertEqual(self.stamp.exists(), index >= 2)
        self.disk_usage.return_value = SimpleNamespace(free=7 * driver.GIB)
        self.Popen.reset_mock()
        self.assertEqual(driver.simulator("owned", self.derived, "new.xcresult"), 1)
        self.Popen.assert_not_called()

    def test_only_manual_diagnostics_can_consume_a_matching_product_index(self):
        with patch("recheck_products.lookup", return_value="verified.xctestrun") as cached:
            self.assertEqual(driver.simulator("owned", self.derived, "fresh.xcresult"), 0)
            cached.assert_not_called()
            self.Popen.reset_mock()
            self.assertEqual(driver.simulator("new", self.derived, "new.xcresult", "-only-testing:example",
                                              focused=True), 0)
            commands = [call.args[0] for call in self.Popen.call_args_list]
            self.assertEqual([command[1] for command in commands], ["simctl", "simctl", "test-without-building"])
            self.assertIn("verified.xctestrun", commands[-1])
            self.assertIn("new.xcresult", commands[-1])
            self.assertIn("platform=iOS Simulator,id=new", commands[-1])
            self.assertIn("-only-testing:example", commands[-1])
            cached.side_effect = ValueError("stale index")
            self.Popen.reset_mock()
            with patch("recheck_products.remember") as remember, patch("recheck_products.compilation_cache", return_value=[]):
                self.assertEqual(driver.simulator("other", self.derived, "third.xcresult", focused=True), 0)
                self.assertEqual(self.Popen.call_args_list[1].args[0][1], "build-for-testing")
                remember.assert_called_once()


if __name__ == "__main__":
    unittest.main()

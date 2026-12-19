import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import recheck
import recheck_pair as pair


A = "AAAAAAAA-ABCD-1234-1234-123456789012"
B = "BBBBBBBB-ABCD-1234-1234-123456789012"


@patch.dict(os.environ, RECHECK_SUITE="pair", MILES_RECHECK_KIND="ipad", MILES_SERIAL="")
class Pair(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name)
        self.result = self.out / "Test.xcresult"
        self.report = Mock()

    def test_partition_is_exact_and_disjoint(self):
        for name in ("pair", "writing", "settings"):
            _, cases = recheck.selection(name)
            left, right = pair.groups(cases)
            self.assertTrue(left and right)
            self.assertFalse(left & right)
            self.assertEqual(left | right, cases)
        for name in ("editor", "smoke"):
            with self.assertRaises(ValueError):
                pair.groups(recheck.selection(name)[1])

    def test_offline_full_and_changed_keep_exact_methods_and_exclusion(self):
        only = "-only-testing:"
        unit = "MilesWriteTests/BoardTests"
        for selectors in [(pair.LIVE_SKIP,), (only + unit, only + "MilesWriteUITests/HomeTests", pair.LIVE_SKIP),
                          (only + unit, only + "MilesWriteUITests/WritingTests", pair.LIVE_SKIP)]:
            expected = pair.requested(selectors)
            assigned = pair.groups(expected, {case: 1 for case in expected})
            left, right = assigned
            self.assertTrue(any(case.startswith("MilesWriteUITests/") for case in left))
            self.assertTrue(right and all(case.startswith("MilesWriteUITests/") for case in right))
            self.assertEqual(left | right, expected)
            self.assertFalse(left & right)
            flags = pair.first_filters(selectors, assigned)
            self.assertIn(pair.LIVE_SKIP, flags)
            include = [arg[len(only):] for arg in flags if arg.startswith(only)]
            skip = {arg.split(":", 1)[1] for arg in flags if arg.startswith("-skip-testing:")}
            self.assertEqual(recheck.expand(include) - skip, left)
        for selectors in [(), (pair.LIVE_SKIP, pair.LIVE_SKIP), (only + "unknown", pair.LIVE_SKIP)]:
            with self.assertRaises(ValueError):
                pair.requested(selectors)

    def test_unexpected_skip_fails_even_with_correct_total(self):
        (self.out / "summary.json").write_text(json.dumps(dict(result="Passed", passedTests=0,
            failedTests=0, skippedTests=1)))
        for case in [pair.WIDGET, recheck.PAIR[0]]:
            target, suite, method = case.split("/")
            (self.out / "lane.log").write_text(f"Test Case '-[{target}.{suite} {method}]' skipped (0.1 seconds).\n")
            if case == pair.WIDGET:
                recheck.verify(self.out, {case}, "lane.log", pair.WIDGET)
            else:
                with self.assertRaises(ValueError):
                    recheck.verify(self.out, {case}, "lane.log", pair.WIDGET)
            with self.assertRaises(ValueError):
                recheck.verify(self.out, {case}, "lane.log")

    @patch("os.getloadavg", return_value=(3, 2, 1))
    @patch("subprocess.check_output", return_value="10\n17179869184\n1\n")
    def test_preflight_and_serial_switch(self, probe, load):
        self.assertTrue(pair.capacity((30, 60), self.report))
        for space in ((29, 60), (30, 59)):
            self.assertFalse(pair.capacity(space, self.report))
        load.return_value = (11, 2, 1)
        self.assertFalse(pair.capacity((40, 100), self.report))
        load.return_value = (3, 2, 1)
        for response in ("10\n17179869184\n2", "10\n8589934592\n1", "4\n17179869184\n1", ""):
            probe.return_value = response
            self.assertFalse(pair.capacity((40, 100), self.report))
        with patch.dict(os.environ, MILES_SERIAL="true"):
            probe.reset_mock()
            self.assertFalse(pair.capacity((40, 100), self.report))
            probe.assert_not_called()

    @patch("subprocess.check_output")
    def test_current_cpu_sample_omits_boot_average(self, probe):
        probe.return_value = "CPU usage: 5% user, 5% sys, 90% idle\nCPU usage: 22% user, 16% sys, 62.0% idle\n"
        self.assertEqual(pair.idle_cpu(), 62)
        probe.return_value = "CPU usage: 5% user, 5% sys, 90% idle\n"
        with self.assertRaises(ValueError):
            pair.idle_cpu()

    @patch("time.sleep")
    @patch("os.getloadavg", return_value=(57.9, 20, 10))
    @patch("recheck_pair.idle_cpu", return_value=71)
    @patch("recheck_pair.memory_sample", return_value=(0, 0))
    @patch("subprocess.check_output")
    def test_post_build_recovery_with_low_cache_needs_normal_pressure(self, probe, memory, cpu, load, sleep):
        for last in (1, 4):
            probe.side_effect = ["10\n17179869184\n2", "2", str(last)]
            self.assertEqual(pair.capacity((34, 165), self.report, settle=10), last == 1)
        self.assertEqual(cpu.call_count, 4)

    @patch("subprocess.check_output")
    def test_vm_stats_use_actual_page_size(self, probe):
        probe.return_value = ("Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
                              "Pages free:    1024.\nFile-backed pages:    65536.\nSwapouts:    6.\n")
        self.assertEqual(pair.memory_sample(), ((1024 + 65536) * 16384, 6 * 16384))

    @patch("time.sleep")
    @patch("os.getloadavg", return_value=(73, 20, 10))
    @patch("recheck_pair.idle_cpu", return_value=79)
    @patch("recheck_pair.memory_sample")
    @patch("subprocess.check_output")
    def test_warning_requires_two_stable_intervals(self, probe, memory, cpu, load, sleep):
        for delta in [0, 32 * 2**20]:
            probe.side_effect = ["10\n17179869184\n2", "2", "2", "4"]
            memory.side_effect = [(2**31, n * delta) for n in range(4)]
            self.assertEqual(pair.capacity((37, 163), self.report, settle=10), delta == 0)

    @patch("subprocess.check_output")
    @patch("subprocess.run")
    def test_never_remove_primary_and_delete_companion_on_failure(self, run, create):
        create.return_value = A.lower()
        with pair.companion(A, self.report) as second:
            self.assertIsNone(second)
        run.assert_not_called()
        create.return_value = B
        run.side_effect = [subprocess.TimeoutExpired("boot", 150), None, None]
        with pair.companion(A, self.report) as second:
            self.assertIsNone(second)
        self.assertEqual([c.args[0][2:4] for c in run.call_args_list],
                         [["bootstatus", B], ["shutdown", B], ["delete", B]])

    @patch("recheck_pair.memory_sample", return_value=(2**31, 0))
    @patch("subprocess.Popen")
    @patch("subprocess.run")
    def test_failed_lane_is_not_retried(self, run, popen, memory):
        popen.side_effect = [Mock(returncode=0), Mock(returncode=65)]
        result = pair.execute((A, B), "plan.xctestrun", self.result, pair.groups(recheck.PAIR),
                              lambda: (36, 100), self.report)
        self.assertEqual(result, 65)
        self.assertEqual(popen.call_count, 2)
        for call, device, path in zip(popen.call_args_list, (A, B), (self.result, self.out / "second" / self.result.name)):
            cmd = call.args[0]
            self.assertEqual(cmd[:4], ["xcodebuild", "test-without-building", "-xctestrun", "plan.xctestrun"])
            self.assertIn("platform=iOS Simulator,id=" + device, cmd)
            self.assertIn(str(path), cmd)
        run.assert_not_called()

    def test_actual_overlap_and_individual_method_proof(self):
        second = self.out / "second"
        second.mkdir()
        for folder, group in zip([self.out, second], pair.groups(recheck.PAIR)):
            target, suite, method = next(iter(group)).split("/")
            (folder / "summary.json").write_text(json.dumps(dict(result="Passed", passedTests=1,
                totalTestCount=1, failedTests=0, skippedTests=0, expectedFailures=0)))
            (folder / "lane.log").write_text(
                "Test Suite 'MilesWriteUITests.xctest' started at 2026-12-19 16:00:01.000.\n"
                f"Test Case '-[{target}.{suite} {method}]' passed (2.0 seconds).\n"
                "Test Suite 'MilesWriteUITests.xctest' passed at 2026-12-19 16:00:03.000.\n")
        with patch("cached_xcodebuild.report") as report:
            pair.verify_pair(self.out, pair.groups(recheck.PAIR))
            self.assertIn("2.0 秒", report.call_args.args[0])
            self.assertEqual(json.loads((self.out / "summary.json").read_text())["passedTests"], 2)
            (self.out / "first.json").replace(self.out / "summary.json")
            lane = second / "lane.log"
            original = lane.read_text()
            for bad in (original.replace("16:00:", "16:01:"), original * 2, (self.out / "lane.log").read_text()):
                lane.write_text(bad)
                with self.assertRaises(ValueError):
                    pair.verify_pair(self.out, pair.groups(recheck.PAIR))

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

    @patch("subprocess.Popen")
    @patch("subprocess.run")
    def test_failed_lane_is_not_retried(self, run, popen):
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
            pair.verify_pair(self.out, recheck.PAIR)
            self.assertIn("2.0 秒", report.call_args.args[0])
            lane = second / "lane.log"
            original = lane.read_text()
            for bad in (original.replace("16:00:", "16:01:"), original * 2, (self.out / "lane.log").read_text()):
                lane.write_text(bad)
                with self.assertRaises(ValueError):
                    pair.verify_pair(self.out, recheck.PAIR)

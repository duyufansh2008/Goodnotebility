import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import parallel_gate as parallel
import recheck
import recheck_pair as pair

A = "AAAAAAAA-ABCD-1234-1234-123456789012"
B = "BBBBBBBB-ABCD-1234-1234-123456789012"


@patch.dict(os.environ, RECHECK_SUITE="pair", MILES_IPAD_KIND="ipad", MILES_SERIAL="")
class Pair(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name)
        self.result = self.out / "Test.xcresult"
        self.report = Mock()

    @patch("os.getloadavg", return_value=(3, 2, 1))
    @patch("subprocess.check_output", return_value="10\n17179869184\n1\n")
    def test_preflight_and_serial_switch(self, probe, load):
        self.assertTrue(parallel.capacity((32, 60), self.report)[0] == 2)
        for space in ((31, 60), (32, 59)):
            self.assertFalse(parallel.capacity(space, self.report)[0] == 2)
        load.return_value = (11, 2, 1)
        self.assertFalse(parallel.capacity((40, 100), self.report)[0] == 2)
        load.return_value = (3, 2, 1)
        for response in ("10\n17179869184\n2", "10\n8589934592\n1", "4\n17179869184\n1", ""):
            probe.return_value = response
            self.assertFalse(parallel.capacity((40, 100), self.report)[0] == 2)
        with patch.dict(os.environ, MILES_SERIAL="true"):
            probe.reset_mock()
            self.assertFalse(parallel.capacity((40, 100), self.report)[0] == 2)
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
            self.assertEqual(parallel.capacity((34, 165), self.report, settle=10)[0] == 2, last == 1)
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
    def test_warning_never_promotes_even_with_two_quiet_intervals(self, probe, memory, cpu, load, sleep):
        for delta in [0, 32 * 2**20]:
            probe.side_effect = ["10\n17179869184\n2", "2", "2", "4"]
            memory.side_effect = [(2**31, n * delta) for n in range(4)]
            self.assertEqual(parallel.capacity((37, 163), self.report, settle=10), (1, False))

    @patch("recheck_pair.pressure_level", return_value=2)
    @patch("subprocess.check_output", return_value=B)
    @patch("subprocess.run")
    def test_pressure_after_boot_deletes_companion_before_serial_start(self, run, create, pressure):
        with parallel.extra_ipad(A, True, self.report) as device:
            self.assertIsNone(device)
            self.assertEqual([c.args[0][2:4] for c in run.call_args_list],
                             [["bootstatus", B], ["shutdown", B], ["delete", B]])

    def test_short_ui_methods_never_leave_a_device_without_ui(self):
        for name in ("pair", "settings", "writing"):
            filters, expected = recheck.selection(name)
            for units in ([], ["MilesWriteTests/BoardTests"]):
                selectors = ["-only-testing:" + key for key in units + filters] + ["-skip-testing:" + parallel.LIVE]
                primary, other = parallel.partition_cases(selectors, parallel.inventory(), dict.fromkeys(expected, 1))
                ui = primary[1] & expected
                self.assertTrue(ui and other[1])
                self.assertEqual(ui | other[1], expected)
                self.assertFalse(primary[1] & other[1])

    def test_disjoint_execution_is_not_pair_proof(self):
        logs = [self.out / name for name in ("one", "two")]
        for path in logs:
            path.write_text("Test Suite 'MilesWriteUITests.xctest' started at 2026-12-19 16:00:01.000.\n"
                            "Test Suite 'MilesWriteUITests.xctest' passed at 2026-12-19 16:00:03.000.\n")
        pair.check_overlap(logs, self.report, required=True)
        self.assertIn("2.0 秒", self.report.call_args.args[0])
        logs[1].write_text(logs[1].read_text().replace("16:00:", "16:01:"))
        with self.assertRaises(ValueError):
            pair.check_overlap(logs, self.report, required=True)

    @patch("parallel_gate.capacity", return_value=(2, False))
    @patch("parallel_gate.extra_ipad")
    @patch("parallel_gate.execute", return_value=65)
    def test_one_verified_plan_and_two_destinations_without_retry(self, execute, companion, capacity):
        companion.return_value.__enter__.return_value = B
        plan = self.out / "cached.xctestrun"
        plan.touch()
        selectors = ["-only-testing:" + c for c in recheck.PAIR]
        status = parallel.run(A, self.out, self.result, selectors, [], lambda _: (35, 165),
                              self.report, focused=True, plan=plan)
        self.assertEqual(status, 65)
        execute.assert_called_once()
        self.assertTrue(execute.call_args.kwargs["dual"])
        commands = execute.call_args.args[0]
        self.assertEqual(len(commands), 2)
        for device, (_, cmd, _, _) in zip((A, B), commands):
            self.assertEqual(cmd[:4], ["xcodebuild", "test-without-building", "-xctestrun", str(plan)])
            self.assertIn("platform=iOS Simulator,id=" + device, cmd)
            self.assertEqual(sum(arg.startswith("-only-testing:") for arg in cmd), 1)

    @patch("recheck_pair.memory_sample", side_effect=[(2**31, 0), (2**31, 256 * 2**20)])
    @patch("recheck_pair.pressure_level", return_value=2)
    @patch("parallel_gate.time.monotonic", side_effect=[1, 7])
    @patch("os.killpg")
    @patch("subprocess.Popen")
    def test_swap_burst_stops_both_owned_processes(self, launch, kill, clock, level, sample):
        children = [Mock(pid=i) for i in (123, 456)]
        for child in children:
            child.poll.return_value = None
        launch.side_effect = children
        commands = [(label, ["xcodebuild"], self.out / label, None) for label in ("one", "two")]
        with self.assertRaisesRegex(ValueError, "换出量"):
            parallel.execute(commands, self.out, lambda _: (35, 165), self.report, dual=True)
        self.assertEqual([call.args[0] for call in kill.call_args_list], [123, 456])

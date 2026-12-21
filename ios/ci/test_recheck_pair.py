"""Synthetic cross-runner admission and single-device execution checks."""
from contextlib import ExitStack
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import native_slot as slot
import parallel_gate as parallel
import recheck
import recheck_pair as pair


class Pair(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory())).resolve()
        self.thermal = stack.enter_context(patch("native_slot.thermal_limit", return_value=None))
        self.locks = [(stack.enter_context(slot.lock_file(self.root, "start")),
                       stack.enter_context(slot.lock_file(self.root, "main"))) for _ in range(3)]

    @patch("native_slot.enough_memory", return_value=True)
    @patch("native_slot.can_join", return_value=True)
    def test_admit_one_sibling_during_build_and_reuse_freed_slot(self, can_join, _memory):
        first, second, third = self.locks
        self.assertEqual(slot.admit(*first), "first")
        can_join.assert_not_called()
        self.assertEqual(slot.admit(*second), "second")
        self.assertIsNone(slot.admit(*third))
        slot.release(first[1])
        with patch("native_slot.subprocess.Popen") as popen:
            child = popen.return_value
            child.wait.side_effect = [slot.subprocess.TimeoutExpired("test", 5), 0]
            self.assertEqual(slot.supervise("second", *second, "full"), 0)
        self.assertEqual(slot.admit(*third), "second")
        self.assertEqual(can_join.call_count, 2)

    @patch("native_slot.enough_memory", return_value=True)
    @patch("native_slot.can_join", return_value=False)
    def test_waiter_becomes_primary_on_release_even_under_pressure(self, _join, _memory):
        first, second, _ = self.locks
        self.assertEqual(slot.admit(*first), "first")
        self.assertIsNone(slot.admit(*second))
        slot.release(first[1])
        self.assertEqual(slot.admit(*second), "first")

    @patch("native_slot.shutil.disk_usage", return_value=Mock(free=32 * slot.GIB))
    @patch("recheck_pair.idle_cpu", return_value=0)
    @patch("recheck_pair.pressure_level", return_value=2)
    @patch("recheck_pair.memory_sample")
    def test_available_memory_alone_gates_memory_even_with_swap_or_pressure(self, memory, level, cpu, disk):
        first, second, third = self.locks
        memory.return_value = (slot.GIB - 1, None)
        self.assertIsNone(slot.admit(*first))
        memory.return_value = (slot.GIB, None)
        self.assertEqual(slot.admit(*second), "first")
        memory.return_value = (slot.GIB - 1, 0)
        self.assertIsNone(slot.admit(*first))
        memory.return_value = (slot.GIB, 874 * 2**20)
        self.assertEqual(slot.admit(*third), "second")
        level.assert_not_called()
        cpu.assert_not_called()
        self.assertIsNone(slot.admit(*first))
        slot.release(third[0])
        slot.release(second[1])
        self.assertEqual(slot.admit(*first), "first")

    @patch("native_slot.subprocess.Popen")
    def test_device_never_exports_or_starts_an_ipad(self, popen):
        popen.return_value.wait.return_value = 0
        self.assertEqual(slot.supervise("first", *self.locks[0], "device"), 0)
        self.assertEqual(popen.call_args.args[0], ["/bin/bash", "ci/package.sh", "verify"])

    def test_only_unclaimed_peer_can_leave_resource_queue_early(self):
        with patch.object(slot, "ROOT", self.root), patch.object(slot.signal, "signal"), \
                patch.object(slot.time, "sleep") as sleep, patch.object(slot.threading, "Thread"), \
                patch.object(slot, "report"), patch.object(slot, "supervise", return_value=65) as start, \
                patch.object(slot, "admit", side_effect=[None, "first", "first", "first"]) as admit, \
                patch("ui_split.peer_expired", side_effect=[True, False, True, False]) as expired:
            self.assertEqual(slot.main("ui-peer"), 0)
            admit.assert_not_called()
            self.assertEqual(slot.main("ui-peer"), 0)
            sleep.assert_called_once_with(6)
            start.assert_not_called()
            for suite in ("ui-peer", "full", "device"):
                self.assertEqual(slot.main(suite), 65)
                self.assertEqual(start.call_args.args[-1], suite)
            self.assertEqual(expired.call_count, 4)

    @patch("native_slot.enough_memory", return_value=True)
    def test_thermal_wait_does_not_hold_launch_lock_or_stop_first(self, _memory):
        self.thermal.return_value = 65
        first, second, third = self.locks
        self.assertEqual(slot.admit(*first), "first")
        self.assertIsNone(slot.admit(*second))
        slot.release(first[1])
        self.assertEqual(slot.admit(*third), "first")

    def test_lock_rejects_symlinks(self):
        (self.root / "alias").symlink_to("start")
        with self.assertRaises(OSError):
            slot.lock_file(self.root, "alias")

    @patch("native_slot.shutil.disk_usage")
    @patch("recheck_pair.pressure_level", return_value=4)
    @patch("recheck_pair.idle_cpu", side_effect=ValueError("CPU sample unavailable"))
    @patch("recheck_pair.memory_sample")
    def test_secondary_requires_both_disks_and_memory_without_cpu_sample(self, memory, cpu, level, disk):
        limits = [10 * slot.GIB, 30 * slot.GIB, slot.GIB]
        for low in (None, 0, 1, 2):
            with self.subTest(low=low):
                values = limits.copy()
                if low is not None:
                    values[low] -= 1
                disk.side_effect = [Mock(free=values[0]), Mock(free=values[1])]
                memory.return_value = (values[2], 512 * 2**20)
                self.assertEqual(slot.can_join(), low is None)
        level.assert_not_called()
        disk.side_effect = [Mock(free=limits[0]), Mock(free=limits[1])]
        memory.side_effect = ValueError("missing sample")
        self.assertFalse(slot.can_join())
        disk.side_effect = OSError("volume unavailable")
        self.assertFalse(slot.can_join())
        cpu.assert_not_called()

    @patch("recheck_pair.memory_sample", return_value=(0, 256 * 2**20))
    @patch("recheck_pair.pressure_level", return_value=2)
    def test_only_stop_secondary_in_an_emergency_below_memory_floor(self, level, sample):
        with self.assertRaisesRegex(RuntimeError, "内存保护"):
            slot.guard(0)
        level.return_value = 4
        with self.assertRaisesRegex(RuntimeError, "内存保护"):
            slot.guard(256 * 2**20)
        sample.return_value = (2 * slot.GIB, 256 * 2**20)
        self.assertEqual(slot.guard(0), 256 * 2**20)
        sample.return_value = (slot.GIB, 256 * 2**20)
        self.assertEqual(slot.guard(0), 256 * 2**20)
        sample.return_value = (slot.GIB - 1, 256 * 2**20)
        with self.assertRaisesRegex(RuntimeError, "内存保护"):
            slot.guard(0)

    @patch("subprocess.check_output")
    def test_vm_stats_and_cpu_use_actual_page_size_and_second_sample(self, probe):
        probe.return_value = ("Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
                              "Pages free:    1024.\nFile-backed pages:    65536.\nSwapouts:    6.\n")
        self.assertEqual(pair.memory_sample(), ((1024 + 65536) * 16384, 6 * 16384))
        probe.return_value = probe.return_value.split("Swapouts")[0]
        self.assertEqual(pair.memory_sample(), ((1024 + 65536) * 16384, None))
        probe.return_value = "CPU usage: 5% user, 5% sys, 90% idle\nCPU usage: 22% user, 16% sys, 62.0% idle\n"
        self.assertEqual(pair.idle_cpu(), 62)

    def test_manual_pair_has_separate_cases_and_real_intervals(self):
        groups = [recheck.selection("pair", part)[1] for part in ("1", "2")]
        self.assertEqual([len(group) for group in groups], [1, 1])
        self.assertEqual(set.union(*groups), set(recheck.PAIR))
        with self.assertRaises(ValueError):
            recheck.selection("pair", "3")
        log = self.root / "sample"
        log.write_text("Test Suite 'MilesWriteUITests.xctest' started at 2026-12-19 16:00:01.000.\n"
                       "Test Suite 'MilesWriteUITests.xctest' passed at 2026-12-19 16:00:03.000.\n")
        start, end = pair.interval(log)
        self.assertEqual((end-start).total_seconds(), 2)

    @patch("parallel_gate.execute", return_value=65)
    def test_single_destination_even_with_multiple_ui_groups(self, execute):
        selectors = ["-only-testing:" + c for c in recheck.PAIR]
        destination = "platform=iOS Simulator,id=one"
        result = parallel.run(self.root, self.root / "Test.xcresult", selectors,
                              ["-destination", destination], lambda _: (35, 165), Mock(), focused=True)
        self.assertEqual(result, 65)
        commands = execute.call_args.args[0]
        self.assertEqual(len(commands), 1)
        command = commands[0][1]
        self.assertIn(destination, command)
        self.assertEqual(command[command.index("-parallel-testing-enabled") + 1], "NO")
        self.assertEqual([v for v in command if v.startswith("-only-testing:")], selectors)

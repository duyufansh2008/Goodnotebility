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
        self.locks = [(stack.enter_context(slot.lock_file(self.root, "start")),
                       stack.enter_context(slot.lock_file(self.root, "main"))) for _ in range(3)]

    @patch("native_slot.can_join", return_value=True)
    def test_wait_during_build_then_admit_exactly_one_sibling(self, can_join):
        first, second, third = self.locks
        self.assertEqual(slot.admit(*first), "first")
        self.assertIsNone(slot.admit(*second))
        can_join.assert_not_called()
        slot.release(first[0])
        self.assertEqual(slot.admit(*second), "second")
        self.assertIsNone(slot.admit(*third))
        slot.release(first[1])
        self.assertIsNone(slot.admit(*third))
        slot.release(second[0])
        self.assertEqual(slot.admit(*third), "first")

    @patch("native_slot.can_join", return_value=False)
    def test_waiter_becomes_primary_on_release_even_under_pressure(self, _):
        first, second, _ = self.locks
        self.assertEqual(slot.admit(*first), "first")
        slot.release(first[0])
        self.assertIsNone(slot.admit(*second))
        slot.release(first[1])
        self.assertEqual(slot.admit(*second), "first")

    def test_lock_rejects_symlinks(self):
        (self.root / "alias").symlink_to("start")
        with self.assertRaises(OSError):
            slot.lock_file(self.root, "alias")

    @patch("native_slot.shutil.disk_usage")
    @patch("recheck_pair.pressure_level")
    @patch("recheck_pair.idle_cpu", return_value=90)
    @patch("recheck_pair.memory_sample", return_value=(0, 0))
    def test_pressure_swap_cpu_and_space_all_gate_concurrency(self, memory, cpu, level, disk):
        disk.return_value.free = 100 * slot.GIB
        level.return_value = 1
        self.assertTrue(slot.can_join())
        level.return_value = 2
        self.assertFalse(slot.can_join())
        level.return_value = 1
        cpu.return_value = 30
        self.assertFalse(slot.can_join())
        cpu.return_value = 80
        memory.side_effect = [(0, 0), (0, 5 * 2**20)]
        self.assertFalse(slot.can_join())
        disk.return_value.free = 31 * slot.GIB
        self.assertFalse(slot.can_join())

    @patch("recheck_pair.memory_sample", return_value=(0, 256 * 2**20))
    @patch("recheck_pair.pressure_level", return_value=2)
    def test_swap_burst_stops_secondary(self, level, sample):
        with self.assertRaisesRegex(RuntimeError, "内存保护"):
            slot.guard(0)
        level.return_value = 4
        with self.assertRaisesRegex(RuntimeError, "内存保护"):
            slot.guard(256 * 2**20)

    @patch("subprocess.check_output")
    def test_vm_stats_and_cpu_use_actual_page_size_and_second_sample(self, probe):
        probe.return_value = ("Mach Virtual Memory Statistics: (page size of 16384 bytes)\n"
                              "Pages free:    1024.\nFile-backed pages:    65536.\nSwapouts:    6.\n")
        self.assertEqual(pair.memory_sample(), ((1024 + 65536) * 16384, 6 * 16384))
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

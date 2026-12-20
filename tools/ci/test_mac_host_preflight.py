"""Synthetic capacity fixtures only; never invokes Xcode, simctl or the network."""

import contextlib
import io
import subprocess
import unittest
from types import SimpleNamespace
from unittest.mock import patch

import mac_host_preflight as preflight

ARGS = ["--work-volume", ".", "--xcode-build", "18B42", "--sdk-version", "27.3",
        "--sdk-build", "24B63", "--host-job-slots", "1"]  # synthetic, not real runner pins
CPU = ("/usr/sbin/sysctl", "-n", "hw.physicalcpu")
RAM = ("/usr/sbin/sysctl", "-n", "hw.memsize")
XCODE = ("/usr/bin/xcodebuild", "-version")
SDK = ("/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
SDK_BUILD = ("/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-build-version")


class HostPreflightTests(unittest.TestCase):
    def run_fixture(self, *, values=None, disk=20, system="Darwin", arch="arm64",
                    directory=True, extra=(), error=None):
        probes = {CPU: "4", RAM: str(16 * preflight.GIB), XCODE: "Xcode 27.3\nBuild version 18B42",
                  SDK: "27.3", SDK_BUILD: "24B63"}
        probes.update(values or {})
        with contextlib.ExitStack() as stack:
            def mock(target, **kwargs):
                return stack.enter_context(patch.object(*target, **kwargs))
            mock((preflight.platform, "system"), return_value=system)
            mock((preflight.platform, "machine"), return_value=arch)
            mock((preflight.os.path, "isdir"), return_value=directory)
            mock((preflight.shutil, "disk_usage"), return_value=SimpleNamespace(free=disk * preflight.GIB))
            probe = mock((preflight, "output"), side_effect=error or (lambda *args: probes[args]))
            stdout = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            stderr = stack.enter_context(contextlib.redirect_stderr(io.StringIO()))
            status = preflight.main(ARGS + list(extra))
            return status, stdout.getvalue(), stderr.getvalue(), probe.call_count

    def test_exact_floors_and_pins(self):
        status, stdout, _, calls = self.run_fixture()
        self.assertEqual((status, calls), (0, 5))
        self.assertIn("not runner registration", stdout)

    def test_does_not_probe_unqualified_host_or_missing_workspace(self):
        for kwargs in ({"system": "Linux"}, {"arch": "x86_64"}, {"directory": False}):
            with self.subTest(kwargs=kwargs):
                status, _, _, calls = self.run_fixture(**kwargs)
                self.assertEqual((status, calls), (1, 0))

    def test_capacity_and_ids_are_independent_gates(self):
        cases = [
            ({"values": {CPU: "3"}}, "physical CPU"),
            ({"values": {RAM: str(16 * preflight.GIB - 1)}}, "memory"),
            ({"disk": 19}, "job volume"),
            ({"extra": ["--host-job-slots", "2"]}, "concurrent Xcode job"),
            ({"values": {XCODE: "Xcode 27.0\nBuild version 18B42"}}, "Xcode"),
            ({"values": {XCODE: "Xcode 27.3\nBuild version 18B43"}}, "Xcode"),
            ({"values": {SDK: "27.0"}}, "--show-sdk-version"),
            ({"values": {SDK_BUILD: "24B64"}}, "--show-sdk-build-version"),
        ]
        for kwargs, expected in cases:
            with self.subTest(expected=expected):
                status, _, stderr, _ = self.run_fixture(**kwargs)
                self.assertEqual(status, 1)
                self.assertIn(expected, stderr)

    def test_two_runners_check_device_count_without_static_cpu_or_ram_floors(self):
        args = ["--host-job-slots", "2", "--simulators-per-runner", "1"]
        self.assertEqual(self.run_fixture(values={CPU: "8"}, extra=args)[0], 0)
        self.assertEqual(self.run_fixture(values={CPU: "6", RAM: str(8 * preflight.GIB)}, extra=args)[0], 0)
        self.assertEqual(self.run_fixture(values={CPU: "8"}, extra=args + ["--host-job-slots", "3"])[0], 1)

    def test_probe_failure_times_out_closed(self):
        status, stdout, stderr, _ = self.run_fixture(error=subprocess.TimeoutExpired("fixture", 30))
        self.assertEqual(status, 1)
        self.assertFalse(stdout)
        self.assertIn("TimeoutExpired", stderr)

    def test_missing_or_malformed_baseline_is_not_accepted(self):
        for extra in (["--sdk-version", "latest"], ["--xcode-build", ""], ["--sdk-build", "*"]):
            with self.subTest(extra=extra), self.assertRaises(SystemExit) as failure:
                self.run_fixture(extra=extra)
            self.assertEqual(failure.exception.code, 2)


if __name__ == "__main__":
    unittest.main()

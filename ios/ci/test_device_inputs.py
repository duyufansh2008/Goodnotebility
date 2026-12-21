"""Exercise the distinction between an ignored path and a clean input tree."""
from pathlib import Path
import subprocess
import tempfile
import unittest

import device_inputs


class DeviceInputs(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.ios = Path(directory.name) / "ios"
        self.ios.mkdir()
        self.git("init", "-q", "..")
        (self.ios / ".gitignore").write_text("*.p12\n")
        for name in device_inputs.ROOTS:
            path = self.ios / name
            path.mkdir()
            (path / "One.swift").write_text("struct One {}")
        self.app = self.ios / "MilesWrite"
        self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "user.name=Fixture", "-c",
                                        "user.email=test@example.invalid", *args], cwd=self.ios)

    def commit(self):
        self.git("add", "-f", ".")
        self.git("commit", "--no-gpg-sign", "-qm", "fixture")

    def test_clean_targets_ignore_unrelated_outputs(self):
        (self.ios / "build").mkdir()
        (self.ios / "build/output").touch()
        device_inputs.verify(self.ios)

    def test_ignored_private_material_is_not_a_clean_input(self):
        (self.app / "ignored.p12").touch()
        self.assertEqual(self.git("status", "--porcelain"), b"")
        with self.assertRaisesRegex(ValueError, "ignored"):
            device_inputs.verify(self.ios)
        self.commit()
        with self.assertRaisesRegex(ValueError, "Signing material"):
            device_inputs.verify(self.ios)

    def test_tracked_link_and_uncommitted_target_edits_fail(self):
        (self.ios / "MilesWriteUITests/One.swift").write_text("struct Other {}")
        with self.assertRaises(subprocess.CalledProcessError):
            device_inputs.verify(self.ios)
        (self.app / "linked").symlink_to("../MilesWriteTests")
        self.commit()
        with self.assertRaisesRegex(ValueError, "link"):
            device_inputs.verify(self.ios)

"""Offline real-Git fixtures for the manual pilot's Linux-only matrix checkout."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import prove_plan_checkout as proof

ROOT = Path(__file__).resolve().parents[2]


class PlanCheckoutTests(unittest.TestCase):
    def cmd(self, *args, cwd=None, check=True):
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", GITHUB_EVENT_NAME="offline-fixture")
        return subprocess.run(args, cwd=cwd or self.w, env=env, capture_output=True, text=True, check=check)

    def git(self, *args):
        return self.cmd("git", *args).stdout.strip()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.w = Path(tmp.name)
        self.cmd("git", "init", "-q")
        for name in proof.ROOTS:
            shutil.copytree(ROOT / name, self.w / name, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        (self.w / "ios/App").mkdir()
        (self.w / "ios/App/unused").write_text("not an input to the planner")
        self.git("add", ".")
        self.commit()

    def commit(self):
        self.git("-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "-qm", "offline fixture")
        self.sha = self.git("rev-parse", "HEAD")

    def scope(self, dirs=None):
        self.git("sparse-checkout", "init", "--cone")
        self.git("sparse-checkout", "set", *(proof.ROOTS if dirs is None else dirs))

    def ok(self, sha=None):
        return self.cmd(sys.executable, "-I", "-B", str(Path(proof.__file__).resolve()),
                        sha or self.sha, check=False).returncode == 0

    def matrix(self):
        return self.cmd(sys.executable, "-B", "ios/ci/shard_schedule.py", "matrix").stdout

    def test_sparse_and_full_matrix_match(self):
        full = self.matrix()
        self.scope()
        self.assertFalse((self.w / "ios/App/unused").exists())
        self.assertTrue(self.ok())
        self.assertEqual(self.matrix(), full)

    def test_wrong_revision_or_incomplete_input_rejects(self):
        self.scope([p for p in proof.ROOTS if p != "ios/MilesWriteUITests"])
        self.assertFalse(self.ok())
        self.scope()
        self.assertFalse(self.ok("0" * 40))

    def test_missing_modified_and_untracked_reject(self):
        self.scope()
        path = self.w / "ios/ci/smoke-tests.txt"
        text = path.read_text()
        path.unlink()
        self.assertFalse(self.ok())
        path.write_text(text + "\n")
        self.assertFalse(self.ok())
        path.write_text(text)
        (self.w / "ios/MilesWriteTests/Unexpected.swift").write_text("// not committed")
        self.assertFalse(self.ok())

    def test_helper_change_requires_fresh_full_checkout(self):
        path = self.w / "ios/ci/shard_schedule.py"
        path.write_text(path.read_text() + "\n# simulate a newly introduced read\n")
        self.git("add", str(path))
        self.commit()
        self.scope()
        self.assertFalse(self.ok())

    def test_committed_symlink_in_scope_rejects(self):
        (self.w / "ios/MilesWriteTests/Future.swift").symlink_to("../App/unused")
        self.git("add", ".")
        self.commit()
        self.scope()
        self.assertFalse(self.ok())

    def test_committed_shadowing_module_rejects(self):
        (self.w / "ios/ci/json.py").write_text("# would override the standard library")
        self.git("add", ".")
        self.commit()
        self.scope()
        self.assertFalse(self.ok())

    def test_new_inventory_entries_still_reach_the_real_planner(self):
        (self.w / "ios/MilesWriteTests/NewSuite.swift").write_text(
            "final class NewSuite: XCTestCase {\n func testDiscovered() {}\n}\n")
        self.git("add", ".")
        self.commit()
        full = self.matrix()
        self.scope()
        self.assertTrue(self.ok())
        self.assertEqual(self.matrix(), full)
        plan = self.cmd(sys.executable, "-B", "ios/ci/test_shards.py", "plan", "--mode", "full")
        self.assertIn("MilesWriteTests/NewSuite/testDiscovered", plan.stdout)


if __name__ == "__main__":
    unittest.main()

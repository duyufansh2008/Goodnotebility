"""Offline real-Git fixtures for the manual pilot's matrix checkout."""
import errno
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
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
        # On macOS a late directory entry can race rmdir in this disposable
        # Git fixture. Retry only ENOTEMPTY, never a failed checkout assertion.
        def cleanup():
            for delay in (0.05, 0.2):
                try:
                    tmp.cleanup()
                    return
                except OSError as error:
                    if error.errno != errno.ENOTEMPTY:
                        raise
                    time.sleep(delay)
            tmp.cleanup()

        self.addCleanup(cleanup)
        self.w = Path(tmp.name)
        self.cmd("git", "init", "-qb", "main")
        (self.w / "tools/ci").mkdir(parents=True)
        shutil.copyfile(Path(proof.__file__), self.w / "tools/ci/prove_plan_checkout.py")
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

    def test_ownership_reader_is_import_only_and_drift_requires_full_checkout(self):
        # The full matrix must stay usable without the native Xcode project.
        # The new import is still covered by an exact reviewed content hash.
        self.scope()
        self.assertFalse((self.w / "ios/MilesWrite.xcodeproj/project.pbxproj").exists())
        self.assertTrue(self.ok())
        plan = self.matrix().splitlines()
        self.assertTrue(plan[0].startswith("matrix="))
        imported = self.w / "ios/ci/native_membership.py"
        imported.write_text(imported.read_text() + "\n# unreviewed reader revision\n")
        self.git("add", str(imported))
        self.commit()
        self.assertFalse(self.ok())

    def test_actual_opt_in_step_and_fallback(self):
        # Run only the planner checkout step, substituting a local remote:
        # no token, GitHub connection, Xcode process or workflow dispatch.
        from textwrap import dedent
        workflow = (ROOT / ".github/workflows/ios-split-pilot.yml").read_text()
        plan = workflow.split("\n  plan:\n", 1)[1].split("\n  static:\n", 1)[0]
        shell = dedent(plan.split("        run: |\n", 1)[1].split("      - name:", 1)[0])
        remote = "https://github.com/duyufansh2008/Goodnotebility.git"
        for sha, accepts in [(self.sha, True), ("0" * 40, False)]:
            with self.subTest(sha=sha), tempfile.TemporaryDirectory() as checkout:
                out = Path(checkout) / "out"
                out.touch()
                config = Path(checkout) / "gitconfig"
                self.cmd("git", "config", "--file", str(config), "url."+self.w.as_uri()+".insteadOf", remote)
                env = dict(os.environ, GITHUB_SHA=sha, GITHUB_OUTPUT=str(out), RUNNER_TEMP=checkout,
                           GIT_CONFIG_GLOBAL=str(config), GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0")
                subprocess.run(["bash", "-c", shell], cwd=checkout, env=env, check=True,
                               capture_output=True)
                self.assertEqual(out.read_text(), "verified=true\n" if accepts else "")
        self.assertIn("if: steps.narrow.outputs.verified != 'true'", plan)
        self.assertIn("ref: ${{ github.sha }}\n          path: full-plan", plan)
        self.assertIn("steps.narrow.outputs.verified == 'true' && format('{0}/narrow-plan', runner.temp) || 'full-plan'", plan)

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

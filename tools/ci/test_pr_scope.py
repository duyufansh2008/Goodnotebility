"""Exercise both sides of the PR decision on disposable, real two-parent merges."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import pr_scope as route


class Scope(unittest.TestCase):
    def test_lane_union(self):
        for path, expected in [
            ("ios/README.md", set()), ("docs/plan.md", set()),
            ("ios/ci/test_signing.py", {"ci"}), ("ios/ci/package.sh", {"ci", "device"}),
            ("ios/MilesWriteTests/InkModelTests.swift", {"shared", "simulator"}),
            ("ios/MilesWriteTests/DocsTests.swift", {"simulator"}),
            ("ios/MilesWriteUITests/HomeTests.swift", {"simulator"}),
            ("ios/MilesWrite/Assets.xcassets/icon.png", {"shared", "device"}),
            ("ios/MilesWrite/Storage/BoardStore.swift", route.NATIVE),
            ("ios/MilesWrite.xcodeproj/project.pbxproj", route.NATIVE),
            ("ios/NoteOCR/Package.swift", route.NATIVE),
            ("src/components/Icon.svelte", route.BROWSER),
            ("server/access.mjs", route.SERVER), ("tests/server/access.mjs", route.SERVER),
            ("shared/tutor-prompts.json", route.NATIVE | route.WEB_CHECKS),
            ("src/ink/ink.ts", route.WEB_CHECKS), ("tools/ci/pr_scope.py", route.ALL),
        ]:
            with self.subTest(path=path):
                self.assertEqual(route.scope([("M", path), ("A", "docs/more.md")]), expected)
        self.assertEqual(route.scope([("D", "server/old.mjs"), ("A", "src/new.ts")]), route.WEB_CHECKS)
        self.assertEqual(route.scope([("M", "ios/MilesWrite/bad\nname.swift")]), route.ALL)
        for diff in [None, [], [("T", "docs/test.md")]]:
            self.assertEqual(route.scope(diff), route.ALL)

    def test_skip_duplicate_device_build_only_for_verified_swift(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def git(*args):
                return subprocess.check_output(["git", "-C", tmp, *args], text=True).strip()
            git("init", "-q")
            git("config", "user.email", "fixture@example.invalid")
            git("config", "user.name", "Fixture")
            src = "ios/MilesWrite/App/HomeCopy.swift"
            for name in [src, "ios/MilesWrite.xcodeproj/project.pbxproj",
                         "ios/MilesWriteTests/BoardTests.swift", "ios/MilesWriteTests/SettingsTests.swift",
                         "ios/MilesWriteUITests/HomeTests.swift", "tools/ci/pr_scope.py",
                         "ios/ci/pr_tests.py", "ios/ci/pr_impact.py", "ios/ci/native_membership.py"]:
                dest = root / name
                dest.parent.mkdir(exist_ok=True, parents=True)
                shutil.copyfile(route.ROOT / name, dest)
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            git("checkout", "-qb", "feature")
            with (root / src).open("a") as stream:
                stream.write("\n// fixture\n")
            (root / "docs").mkdir()
            (root / "docs/note.md").write_text("notes")
            git("add", ".")
            git("commit", "-qm", "feature")
            head = git("rev-parse", "HEAD")
            git("checkout", "-q", "--detach", base)
            git("merge", "--no-ff", "-qm", "merge", head)
            sha = git("rev-parse", "HEAD")
            with patch.object(route, "ROOT", root):
                self.assertIsNone(route.changes(head, base, sha))
                self.assertIsNone(route.changes(base, head, base))
                self.assertEqual(route.changes(base, head, sha), [("A", "docs/note.md"), ("M", src)])
            def plan(expected_head):
                out = root / "outputs"
                out.unlink(missing_ok=True)
                env = dict(os.environ, GITHUB_EVENT_NAME="pull_request", PR_BASE_SHA=base, PR_HEAD_SHA=expected_head,
                           GITHUB_SHA=sha, GITHUB_OUTPUT=str(out), GITHUB_STEP_SUMMARY=str(root / "summary"))
                subprocess.run(["python3", "-B", "tools/ci/pr_scope.py", "native"], cwd=tmp, env=env, check=True)
                return dict(line.split("=") for line in out.read_text().splitlines())
            self.assertEqual(plan(base)["device"], "true")
            self.assertEqual(plan(head)["simulator"], "true")
            if os.uname().sysname == "Darwin":
                self.assertEqual(plan(head)["device"], "false")

    def test_conditional_and_unidentified_sources_require_device(self):
        src = "ios/MilesWrite/Assistant/TutorDraft.swift"
        with patch.object(route, "git", side_effect=[b"old", b"#if DEBUG"]):
            self.assertFalse(route.narrow_sources([("M", src)], "a" * 40))
        self.assertFalse(route.narrow_sources([("A", src)], "a" * 40))
        self.assertFalse(route.narrow_sources([("M", "ios/Podfile")], "a" * 40))

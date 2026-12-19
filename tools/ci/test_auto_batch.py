"""Only synthetic PRs. Do not dispatch real builds for queue fixtures."""
import subprocess
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import auto_batch
import batch_queue
import batch_rules


def item(n, path=None):
    return dict(pr=n, head=str(n)*40, time=1000, paths=[path or f"{n}.swift"], solo=False)


class AutomaticTests(unittest.TestCase):
    def test_deadlines_and_conflicts(self):
        group = [item(n) for n in range(1, 5)]
        for size, wait in [(1, 600), (2, 300), (3, 300), (4, 0)]:
            self.assertEqual(batch_queue.choose(group[:size], 1000 + wait), group[:size])
            if wait:
                self.assertEqual(batch_queue.choose(group[:size], 999 + wait), [])
        group[1]["paths"] = group[0]["paths"]
        self.assertEqual(batch_queue.choose(group, 1000), [])
        self.assertEqual(batch_queue.choose(group, 1300), [group[0], *group[2:]])
        group[3]["solo"] = True
        self.assertEqual(batch_queue.choose(group, 1300), group[3:])

    def test_only_ordinary_prs_are_deferred(self):
        pr = dict(draft=False, title="改进画布", base={"ref": "main"}, head={"ref": "feature/ink"}, labels=[])
        changes = [("M", "ios/MilesWrite/Canvas/DeskControls.swift"), ("M", "ios/CHANGELOG.md"),
                   ("M", "ios/MilesWrite/Localizable.xcstrings")]
        self.assertEqual(batch_rules.route(pr, changes, True), "batch")
        self.assertEqual(batch_rules.route(pr, changes, False), "direct")
        self.assertEqual(batch_rules.route(dict(pr, draft=True), changes, True), "draft")
        self.assertEqual(batch_rules.route(dict(pr, title="【紧急】修复"), changes, True), "full")
        for path in ["Storage/BoardStore", "Sync/CloudDrive", "App/Recovery", "Settings/Account"]:
            self.assertEqual(batch_rules.policy([f"ios/MilesWrite/{path}.swift"]), "full")
        for path in ["ios/ci/package.sh", "ios/TestPlans/A.xctestplan", ".github/workflows/ios.yml",
                     "ios/MilesWrite/App/X.swift\n", "ios/MilesWrite/App/X.mm"]:
            self.assertEqual(batch_rules.policy([path, changes[0][1]]), "direct")

    def test_single_bad_member_requires_final_combination(self):
        seen = []

        def check(numbers):
            seen.append(numbers)
            return None if 4 in numbers else "d"*40

        self.assertEqual(auto_batch.isolate([1, 2, 3, 4], check)["passed"], [1, 2, 3])
        self.assertEqual(seen, [[1, 2, 3, 4], [1, 2], [3, 4], [3], [4], [1, 2, 3]])
        self.assertFalse(auto_batch.isolate([1, 2], lambda group: len(group) == 1)["passed"])

    def test_no_green_on_new_head_or_new_queue_ticket(self):
        for changed in (dict(head="a"*40), dict(ticket="new")):
            with patch.object(batch_queue, "pending", return_value={1: dict(item(1), **changed)}), \
                    patch.object(batch_queue, "summary"), patch.object(subprocess, "run") as write:
                batch_queue.publish("f"*40, [item(1)], {"passed": [1], "tree": "b"*40})
                write.assert_not_called()

    def test_four_features_share_one_detached_tree_with_additive_notes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                return subprocess.check_output(["git", "-C", directory, *args], text=True).strip()

            git("init", "-q", "-b", "main")
            git("config", "user.name", "Fixture")
            git("config", "user.email", "fixture@invalid")
            notes = root / "ios/CHANGELOG.md"
            notes.parent.mkdir()
            notes.write_text("## Updates\n")
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            selected = []
            for n in range(1, 5):
                git("switch", "-qc", f"feature{n}", base)
                src = root / f"ios/MilesWrite/App/Feature{n}.swift"
                src.parent.mkdir(parents=True, exist_ok=True)
                src.write_text(f"struct Feature{n} {{}}\n")
                notes.write_text(f"## Updates\n- {n}\n")
                git("add", ".")
                git("commit", "-qm", f"feature{n}")
                selected.append(dict(pr=n, head=git("rev-parse", "HEAD"), tree=git("rev-parse", "HEAD^{tree}"),
                                     merge="0"*40))
                git("switch", "-q", "main")
            for group in [[1], [1, 2, 3, 4]]:
                result = auto_batch.candidate(base, selected, group, directory)
                contents = git("show", result["combined_commit"] + ":ios/CHANGELOG.md")
                self.assertEqual(set(contents.splitlines()[1:]), {f"- {n}" for n in group})
                self.assertFalse(result["merge_authorized"])
                self.assertEqual(git("rev-parse", "HEAD"), base)

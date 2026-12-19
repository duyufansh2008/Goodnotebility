"""Only synthetic PRs. Do not dispatch real builds for queue fixtures."""
import subprocess
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import auto_batch
import backlog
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

    def test_backlog_pins_singletons_and_overlaps(self):
        self.assertEqual(backlog.pins("12@" + "a"*40), {12: "a"*40})
        for bad in ["12@main", "4@" + "a"*40 + ",4@" + "b"*40, "8@" + "c"*40 + ",9@" + "c"*40]:
            with self.assertRaises(ValueError):
                backlog.pins(bad)
        items = [item(1), item(2, "1.swift"), item(3), item(4), item(5), dict(item(6), solo=True)]
        groups = backlog.group(items)
        self.assertEqual(sorted(m["pr"] for g in groups for m in g), list(range(1, 7)))
        self.assertEqual(groups[-1], [items[-1]])
        self.assertTrue(all(len(g) <= 4 and len({m["paths"][0] for m in g}) == len(g) for g in groups))

    def test_backlog_refuses_moved_closed_or_already_queued_heads(self):
        commit = dict(oid="a"*40, status=dict(text=dict(state="SUCCESS", creator=dict(login="github-actions"))),
                      statusCheckRollup=dict(contexts=dict(pageInfo=dict(hasNextPage=False),
                                 nodes=[dict(name="simulator", status="COMPLETED", conclusion="FAILURE")])))
        pr = dict(number=1, isDraft=False, headRefOid="a"*40, reviewDecision=None,
                  headRepository=dict(nameWithOwner=batch_queue.REPO), headRefName="feature", title="修复",
                  author=dict(login=batch_queue.REPO.split("/")[0]), commits=dict(nodes=[dict(commit=commit)]),
                  labels=dict(nodes=[], pageInfo=dict(hasNextPage=False)),
                  files=dict(pageInfo=dict(hasNextPage=False), nodes=[
                      dict(path="ios/MilesWrite/Storage/BoardStore.swift", changeType="MODIFIED")]))
        record = backlog.eligible(pr, "a"*40, "f"*40)
        self.assertTrue(record["solo"])
        for changed in [None, dict(pr, isDraft=True), dict(pr, headRefOid="c"*40), dict(pr, reviewDecision="CHANGES_REQUESTED")]:
            self.assertFalse(backlog.matches("f"*40, {1: changed}, [record]))
        commit["status"]["auto"] = dict(state="PENDING")
        self.assertFalse(backlog.matches("f"*40, {1: pr}, [record]))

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

            notes.write_text("## Updates\n- main\n")
            git("commit", "-qam", "advance main")
            newer = git("rev-parse", "HEAD")
            members = [dict(pr=m["pr"], head=m["head"], solo=False,
                            paths=[f"ios/MilesWrite/App/Feature{m['pr']}.swift"]) for m in selected]
            preview = backlog.build(newer, members, checkout=directory)
            actual = backlog.build(newer, members, materialize=True, checkout=directory)
            self.assertEqual(preview, actual)
            contents = git("show", actual["combined_commit"] + ":ios/CHANGELOG.md")
            self.assertEqual(set(contents.splitlines()[1:]), {"- main", "- 1", "- 2", "- 3", "- 4"})
            self.assertEqual(git("rev-parse", "HEAD"), newer)
            source = root / "ios/MilesWrite/App/Feature1.swift"
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text("struct Different {}\n")
            git("add", ".")
            git("commit", "-qm", "conflicting source")
            with self.assertRaisesRegex(ValueError, "合并冲突"):
                backlog.build(git("rev-parse", "HEAD"), members, checkout=directory)

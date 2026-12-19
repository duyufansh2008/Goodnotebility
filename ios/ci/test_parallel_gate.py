import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import mac_slots
import offline_gate as gate
import parallel_gate as parallel

A, B, C, D, TREE = (letter * 40 for letter in "abcde")
UNIT = "MilesWriteTests/BoardTests/testFirstOpenThenSaveAndReopen"
UI = "MilesWriteUITests/HomeTests/testOpen"
LIVE_SKIP = "-skip-testing:" + gate.LIVE


def line(case, state="passed"):
    target, suite, method = case.split("/")
    return f"Test Case '-[{target}.{suite} {method}]' {state} (1.0 seconds)."


def summary(count, skipped=0):
    return dict(result="Passed", totalTestCount=count, passedTests=count - skipped,
                skippedTests=skipped, failedTests=0, expectedFailures=0)


class Gates(unittest.TestCase):
    def test_full_and_selected_shards_have_exact_union(self):
        cases = gate.inventory()
        self.assertTrue(gate.sample() <= cases)
        self.assertNotIn(gate.LIVE, cases)
        for only in [[], ["MilesWriteUITests/WritingTests", UNIT], [UNIT]]:
            filters = ["-only-testing:" + c for c in only] + [LIVE_SKIP]
            halves = parallel.partition_cases(filters, cases, {})
            expected = {c for c in cases if not only or any(c == v or c.startswith(v + "/") for v in only)}
            total = []
            for args, group in halves:
                if not group:
                    continue
                include = [v.split(":", 1)[1] for v in args if v.startswith("-only-testing:")]
                exclude = [v.split(":", 1)[1] for v in args if v.startswith("-skip-testing:")]
                seen = {c for c in cases | {gate.LIVE} if c not in exclude and
                        (not include or any(c == v or c.startswith(v + "/") for v in include))}
                self.assertEqual(seen, group)
                total.extend(group)
            self.assertEqual(sorted(total), sorted(expected))
        for invalid in ([], ["-only-testing:unknown", LIVE_SKIP], [LIVE_SKIP, LIVE_SKIP]):
            with self.assertRaises(ValueError):
                parallel.partition_cases(invalid, cases, {})

    def test_exact_outcomes_no_duplicate_or_new_skip(self):
        passed = [line(UNIT), line(UI)]
        cases = {UNIT, UI}
        self.assertEqual(gate.validate(summary(2), passed, cases), [])
        self.assertEqual(gate.validate(summary(3, 1), passed + [line(gate.WIDGET, "skipped")],
                                       cases | {gate.WIDGET}), [gate.WIDGET])
        for info, lines in [(summary(2), passed[:1]), (summary(2), passed + passed),
                            (summary(2), [line(UNIT), line(gate.WIDGET)]),
                            (summary(3), passed + [line(gate.WIDGET)]),
                            (summary(2, 1), [line(UI, "skipped"), line(UNIT)]),
                            (summary(1), passed), (dict(summary(2), failedTests=1), passed),
                            (dict(summary(2), expectedFailures=1), passed)]:
            with self.assertRaises(ValueError):
                gate.validate(info, lines, cases)

    def test_memory_disk_and_load_limit_workers(self):
        self.assertEqual(parallel.resources(10, 16, 36, 100, 1, 2), (2, False))
        self.assertEqual(parallel.resources(10, 24, 36, 100, 1, 2), (2, True))
        for values in [(8, 16, 15, 90, 1, 2), (8, 24, 40, 70, 2, 1),
                       (8, 24, 40, 30, 1, 1), (8, 24, 40, 80, 1, 9)]:
            self.assertEqual(parallel.resources(*values), (1, False))

    def test_branch_paths_are_bounded_and_stable(self):
        self.assertTrue(all(0 <= mac_slots.slot(str(i)) < 4 for i in range(100)))
        with tempfile.TemporaryDirectory() as d:
            root = Path(d) / "review/Xcode-27C47"
            root.mkdir(parents=True)
            with patch("mac_slots.shutil.disk_usage") as usage:
                usage.return_value.free = 100 * parallel.GIB
                p = mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test"))
                self.assertEqual(p.parent, root)
                self.assertEqual(p, mac_slots.select(root, dict(GITHUB_REF="refs/heads/topic/test")))
                usage.return_value.free = 30 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), root)

    def test_failed_boot_falls_back_before_tests_and_removes_only_owned_device(self):
        owned = "AAAAAAAA-ABCD-1234-1234-123456789012"
        with patch.dict(os.environ, MILES_IPAD_KIND="ipad"), patch.object(
                parallel.subprocess, "check_output", return_value=owned), patch.object(
                parallel.subprocess, "run", side_effect=[OSError(), None, None]) as run:
            with parallel.extra_ipad("primary", True, lambda _: None) as other:
                self.assertIsNone(other)
            self.assertEqual([c.args[0][2:4] for c in run.call_args_list],
                             [["bootstatus", owned], ["shutdown", owned], ["delete", owned]])

    def test_receipt_non_transitive_and_bound_to_pr_merge(self):
        repo = dict(full_name=gate.REPO)
        user = dict(login=gate.OWNER)
        pr = dict(number=9, merged_at="now", merge_commit_sha=D, head=dict(repo=repo, sha=B),
                  base=dict(repo=repo, ref="main"))
        run = dict(id=30, run_attempt=2, event="pull_request", path=".github/workflows/ios.yml",
                   status="completed", conclusion="success", head_sha=B, repository=repo,
                   head_repository=repo, actor=user, triggering_actor=user)
        job = dict(name="simulator", run_id=30, head_sha=B, status="completed", conclusion="success",
                   steps=[dict(name=k, conclusion="success") for k in ("Test on iPad simulator", "Upload full PR receipt")])
        proof = dict(version=1, run=30, attempt=2, pr=9, base=A, head=B, merge=C, inputs=dict(tree=TREE), skipped=[])
        def get(path, binary=False):
            if binary:
                out = io.BytesIO()
                with zipfile.ZipFile(out, "w") as archive:
                    archive.writestr("offline-receipt.json", json.dumps(proof))
                return out.getvalue()
            if path.startswith("commits/"):
                return [pr]
            if path.startswith("actions/workflows/"):
                return dict(workflow_runs=[run])
            if "/jobs?" in path:
                return dict(jobs=[job])
            if "/artifacts?" in path:
                return dict(artifacts=[dict(name="offline-pr-2", expired=False, size_in_bytes=512, id=1)])
            return dict(sha=C, tree=dict(sha=TREE), parents=[dict(sha=A), dict(sha=B)])
        self.assertEqual(gate.candidate(D, A, TREE, get), proof)
        for item, field, val in [(run, "event", "push"), (job, "steps", []), (run, "conclusion", "cancelled"),
                                 (proof, "base", C), (proof, "attempt", 1), (proof, "skipped", [UNIT]),
                                 (proof, "merge", A), (pr, "merge_commit_sha", C), (proof, "pr", 11)]:
            with patch.dict(item, {field: val}), self.assertRaises(ValueError):
                gate.candidate(D, A, TREE, get)
        with self.assertRaises(ValueError):
            gate.candidate(D, A, B, get)

    def test_main_only_and_changed_dependencies_fail_closed(self):
        with tempfile.TemporaryDirectory() as d:
            receipt = Path(d) / "proof"
            receipt.write_text(json.dumps(dict(run=30, inputs=dict(packages="original"))))
            with patch.dict(os.environ, GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main",
                            GITHUB_REPOSITORY=gate.REPO, MILES_PRIOR_RECEIPT=str(receipt)), patch.object(
                            gate, "inputs", return_value=dict(packages="original")) as stamp:
                self.assertEqual(gate.promotion(), 30)
                with patch.dict(os.environ, GITHUB_REF="refs/tags/ios-v1"):
                    self.assertIsNone(gate.promotion())
                stamp.return_value = dict(packages="changed")
                self.assertIsNone(gate.promotion())

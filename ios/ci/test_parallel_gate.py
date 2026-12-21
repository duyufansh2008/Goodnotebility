import io
import json
import os
from pathlib import Path
import sys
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
    def test_progress_reports_observed_results_and_silence_without_replaying_test_lines(self):
        progress = parallel.TestProgress({UNIT, UI, gate.WIDGET}, 10)
        with patch("builtins.print") as output:
            progress.update(b"", 29)
            output.assert_not_called()
            progress.update(b"", 30)
            self.assertIn("尚未收到测试输出", output.call_args.args[0])
            partial = line(UI).encode()
            lines = [line(UNIT), line(UNIT), line(gate.WIDGET, "skipped"),
                     line("MilesWriteTests/OtherTests/testUnselected"), "private fixture"]
            progress.update(("\r\n".join(lines) + "\r\n").encode() + partial[:19], 47)
            progress.update(b"", 50)
            message = output.call_args.args[0]
            self.assertIn("单元通过 1/2 · 界面通过 0/1 · 跳过 1 项", message)
            self.assertIn("距上次测试输出 3 秒", message)
            progress.update(partial[19:] + b"\n", 51)
            progress.update(b"", 70)
            self.assertEqual(output.call_count, 3)
            message = output.call_args.args[0]
            self.assertIn("1 分 00 秒", message)
            self.assertIn("界面通过 1/1", message)
            self.assertIn("距上次测试输出 19 秒", message)
            for call in output.call_args_list:
                self.assertTrue(call.kwargs["flush"])
                self.assertNotIn("private fixture", call.args[0])
                self.assertNotIn("Test Case", call.args[0])

    def test_progress_does_not_hide_split_errors_or_change_the_exit_code(self):
        with tempfile.TemporaryDirectory() as directory, patch("subprocess.Popen") as spawn, \
                patch.object(parallel, "time") as clock, patch("builtins.print") as output:
            log = Path(directory) / "lane-0.log"
            child = spawn.return_value
            child.pid, child.returncode = 123, 65
            child.poll.side_effect = [None, None, None, 65, 65]
            chunks = iter([b"fixture: err", b"or: failed\n", b""])

            def append(_):
                clock.monotonic.return_value += 20
                with log.open("ab") as stream:
                    stream.write(next(chunks))

            clock.monotonic.return_value = 0
            clock.sleep.side_effect = append
            status = parallel.execute([("iPad", ["fixture"], log, None)], directory,
                                      lambda _: (30, 100), lambda _: None, cases={UNIT})
            self.assertEqual(status, 65)
            messages = [call.args[0] for call in output.call_args_list]
            self.assertEqual(sum("报错" in m for m in messages), 1)
            updates = [m for m in messages if "iPad 测试已运行" in m]
            self.assertEqual(len(updates), 3)
            self.assertIn("距上次测试输出 20 秒", updates[-1])
            self.assertEqual(log.read_bytes(), b"fixture: error: failed\n")

    def test_split_diagnostic_cannot_swallow_a_result_or_hide_a_duplicate(self):
        code = ("import os, sys; os.write(2, b'Invalid reflow'); os.write(1, sys.argv[1].encode()); "
                "os.write(2, b'able tokens count\\n'); os.write(2, sys.argv[2].encode())")
        result = line(UNIT) + "\n"
        with tempfile.TemporaryDirectory() as folder, patch("builtins.print"):
            for index, extra in enumerate(("", result)):
                log = Path(folder) / f"lane-{index}.log"
                command = [sys.executable, "-I", "-c", code, result, extra]
                status = parallel.execute([("iPad", command, log, None)], folder,
                                          lambda _: (30, 100), lambda _: None, cases={UNIT})
                self.assertEqual(status, 0)
                self.assertIn("Invalid reflowable tokens count", log.read_text())
                if extra:
                    with self.assertRaises(ValueError):
                        parallel.validate_log(log, summary(1), {UNIT}, print)
                else:
                    parallel.validate_log(log, summary(1), {UNIT}, print)
        with self.assertRaises(ValueError):
            gate.validate(summary(1), ["garbled" + result], {UNIT})

    def test_progress_never_joins_fragments_from_different_streams(self):
        progress = parallel.TestProgress({UNIT}, 0)
        record = (line(UNIT) + "\n").encode()
        progress.update(record[:12], 1, "out")
        progress.update(record[12:], 2, "err")
        self.assertFalse(progress.results)
        progress.update(record[12:], 3, "out")
        self.assertEqual(progress.results, {UNIT: "passed"})

    def test_one_device_runs_the_exact_selection(self):
        cases = gate.inventory()
        self.assertTrue(gate.sample() <= cases)
        self.assertNotIn(gate.LIVE, cases)
        for only in [[], ["MilesWriteUITests/WritingTests", UNIT], [UNIT]]:
            filters = ["-only-testing:" + c for c in only] + [LIVE_SKIP]
            expected = {c for c in cases if not only or any(c == v or c.startswith(v + "/") for v in only)}
            self.assertEqual(parallel.selected_cases(filters, cases), expected)
        for invalid in ([], ["-only-testing:unknown", LIVE_SKIP], [LIVE_SKIP, LIVE_SKIP]):
            with self.assertRaises(ValueError):
                parallel.selected_cases(invalid, cases)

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

    def test_no_extra_device_compiler_when_two_runners_enabled(self):
        with patch.dict(os.environ, MILES_SIM_POOL="true"):
            self.assertFalse(parallel.device_capacity((36, 100)))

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
                usage.return_value.free = 89 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), root)
                (p / "simulator/DerivedData/Build").mkdir(parents=True)
                usage.return_value.free = 80 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), p)
                usage.return_value.free = 79 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), root)

    def test_receipt_non_transitive_and_bound_to_pr_merge(self):
        repo = dict(id=gate.REPO_ID, full_name=gate.REPO, private=False)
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
                                 (run, "head_repository", dict(repo, id=123)), (run, "triggering_actor", None),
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

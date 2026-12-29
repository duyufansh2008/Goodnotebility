"""Offline-only fixtures. No remote, SDK, credentials or project configuration."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1] / "agents"
sys.path.insert(0, str(TOOLS))
import health
import parallel
import sources


class History(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmp.name)
        self.run_git("init", "-q")
        self.run_git("config", "user.name", "Fixture")
        self.run_git("config", "user.email", "fixture@example.invalid")
        self.run_git("config", "commit.gpgSign", "false")
        self.source = Path("ios/MilesWrite/Canvas/Ink.swift")
        self.source.parent.mkdir(parents=True)
        self.original = "struct Ink {\n    func draw() {\n        begin()\n        finish()\n    }\n    func erase() {}\n}\n"
        self.initial = self.save(self.original)

    def run_git(self, *args):
        return subprocess.check_output(["git", *args], text=True).strip()

    def save(self, content, *parents, subject="change"):
        self.source.write_text(content)
        self.run_git("add", ".")
        args = [flag for p in parents for flag in ("-p", p)]
        return self.run_git("commit-tree", self.run_git("write-tree"), *args, "-m", subject)

    def test_intervals_functions_renames_and_dependencies(self):
        a = self.save(self.original.replace("begin()", "start()"), self.initial)
        b = self.save(self.original.replace("finish()", "end()"), self.initial)
        c = self.save(self.original.replace("erase", "clear"), self.initial)
        d = self.save(self.original.replace("begin()", "self.tool = pen"), a)
        def task(oid):
            return {"id": oid, "source": "git", **sources.diff(self.initial, oid)}
        first, second, third, fourth = map(task, (a, b, c, d))
        self.assertEqual(parallel.compare(first, second)["hints"]["symbols"], ["Ink.draw"])
        self.assertEqual(parallel.compare(first, second)["risk"], "高")
        self.assertEqual(parallel.compare(first, third)["risk"], "中")
        self.assertEqual(parallel.compare(first, fourth)["common_lines"], [[str(self.source), 3, 3]])
        self.assertIn("Ink.tool", fourth["state"])
        self.assertEqual(parallel.suggest([fourth, first], [])["merge_order"], [a, d])
        self.assertEqual(dict(sources.read_tree(a))[str(self.source)], self.original.replace("begin()", "start()"))

    def test_body_only_edits_in_distinct_files_share_a_persistence_transaction(self):
        other = self.source.with_name("Library.swift")
        install = "struct Library {\n    func installSync() {\n        apply()\n    }\n}\n"
        journal = "extension BoardStore {\n    func commitJournal() {\n        publish()\n    }\n}\n"
        other.write_text(install)
        base = self.save(journal, self.initial)
        a = self.save(journal.replace("publish()", "replace()"), base)
        other.write_text(install.replace("apply()", "replace()"))
        b = self.save(journal, base)
        tasks = [{"id": sha, "source": "git", **sources.diff(base, sha)} for sha in (a, b)]
        pair = parallel.compare(*tasks)
        self.assertFalse(pair["common_files"])
        self.assertEqual(pair["hints"], {"transactions": ["笔记提交与恢复"]})
        self.assertIn("同步基线", tasks[1]["transactions"])
        self.assertEqual(pair["risk"], "高")

    def test_transaction_context_ends_at_the_next_declaration(self):
        text = ("struct DriveChangeFeed {\n    func observe() {\n        begin()\n    }\n}\n"
                "extension WritingDesk {\n    func ownsDeskWork() {\n        check()\n    }\n"
                "    func display() {\n        draw()\n    }\n}\n")
        base = self.save(text, self.initial)
        for call, hints in (("begin()", ["同步基线"]), ("check()", ["打开与退出笔记"]), ("draw()", [])):
            with self.subTest(call=call):
                head = self.save(text.replace(call, "another()"), base)
                self.assertEqual(sources.diff(base, head)["transactions"], hints)

    def test_cli_with_git_and_local_plan(self):
        a = self.save(self.original.replace("begin()", "start()"), self.initial, subject="修复 (#18)")
        Path("plan.json").write_text('[{"id":"copy","files":["server/other.mjs"]}]')
        def report(script, *args):
            return json.loads(subprocess.check_output([sys.executable, "-B", TOOLS / script, "--json", *args]))
        output = report("parallel.py", "--base", self.initial, "--plan", "plan.json", a)
        self.assertEqual(output["overlap"][0]["risk"], "低")
        self.assertEqual(len(output["parallel_groups"]), 1)
        output = report("health.py", "--base", a, "--conflicts", "--replay-to", a)
        self.assertEqual(output["sample"], [18])
        self.assertEqual(output["replay"]["unavailable"], [18])
        self.assertEqual(output["projection"]["overlap"], output["overlap"])
        self.assertIsNone(output["projection"]["concurrent"])

    def test_project_moves_only_identifiable_members_on_both_sides(self):
        log = Path("ios/CHANGELOG.md")
        log.write_text("draw\n")
        first = self.save(self.original.replace("begin()", "start()"), self.initial, subject="draw (#1)")
        log.write_text("draw\nerase\n")
        second = self.save(self.original.replace("begin()", "start()").replace("erase()", "erase(_ n: Int)"),
                           first, subject="erase (#2)")
        rows = health.sample(second, 2)
        for row in rows:
            row.update(created="2026-01-01", merged="2026-01-02")
        moved = self.source.with_name("Erase.swift")
        moved.write_text("extension Ink {\n    func erase(_ n: Int) {}\n}\n")
        target = self.save(self.original.replace("    func erase() {}\n", ""), second)
        result = health.project(second, target, rows)
        self.assertEqual(result["overlap"]["shared"], 1)  # both PRs touched the release log
        self.assertEqual(result["concurrent"]["replay_independent_notes"], 0)
        self.assertEqual(result["evidence"][0]["estimated"], [str(moved)])
        self.assertEqual(health.overlap(rows)["replay_independent_notes"], 1)
        # A second implementation creates ambiguity. Removing it entirely is also unresolved.
        duplicate = self.source.with_name("Another.swift")
        duplicate.write_text("extension Ink {\n    func erase(_ s: String) {}\n}\n")
        ambiguous = self.save(self.source.read_text(), target)
        duplicate.unlink()
        moved.unlink()
        missing = self.save(self.source.read_text(), ambiguous)
        for ref in (ambiguous, missing):
            fallback = health.project(second, ref, rows)
            self.assertEqual(fallback["overlap"]["replay_independent_notes"], 1)
            self.assertEqual(fallback["evidence"][0]["unresolved"], 1)

    def test_projection_keeps_unknown_scopes_and_keys_in_the_original_target(self):
        root = self.source.parent.parent
        table = root / "Localizable.xcstrings"
        def write(path, *keys):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps({"strings": {k: {} for k in keys}}))
        write(table, "笔")
        base = self.save(self.original, self.initial)
        write(table, "笔", "图形", "复习")
        head = self.save("import Combine\n" + self.original.replace("begin()", "paint()"), base,
                         subject="change (#5)")
        write(root / "Canvas.xcstrings", "图形")
        write(root / "Library.xcstrings", "复习")
        write(root / "Assistant.xcstrings", "复习")
        write(Path("ios/StudyWidget/Canvas.xcstrings"), "图形")
        write(table, "笔")
        moved = self.source.with_name("Draw.swift")
        moved.write_text(self.original.replace("struct Ink", "extension Ink"))
        target = self.save("struct Ink {}\n", head)
        evidence = {item["original"]: item for item in health.project(head, target, health.sample(head, 1))["evidence"]}
        self.assertEqual(evidence[str(table)]["estimated"], [str(root / "Canvas.xcstrings"), str(table)])
        self.assertEqual(evidence[str(table)]["unresolved"], 1)
        self.assertEqual(evidence[str(self.source)]["estimated"], sorted([str(moved), str(self.source)]))
        self.assertEqual(evidence[str(self.source)]["unresolved"], 1)

    def test_first_parent_conflict_replay(self):
        main = self.save("struct Other {}", self.initial, subject="合并 #1：之前")
        feature = self.save("struct Tool {}", self.initial)
        synced = self.save("struct Combined {}", feature, main)
        merged = self.save("struct Combined {}", main, synced, subject="Merge pull request #2 from feature")
        rows = health.sample(merged, 2)
        result = health.replay(merged, rows)
        self.assertEqual(result["syncs"], 1)
        self.assertEqual(result["conflicts"], [{"number": 2, "sha": synced, "files": [str(self.source)]}])
        self.assertEqual(result["unavailable"], [1])


class Advisory(unittest.TestCase):
    def test_report_uses_only_main_history_and_bounded_read_only_permissions(self):
        workflow = (TOOLS.parents[1] / ".github/workflows/engineering-health.yml").read_text()
        for required in ("github.event_name == 'workflow_dispatch'", "github.ref == 'refs/heads/main'",
                         "github.actor == github.repository_owner", "github.triggering_actor == github.repository_owner",
                         "vars.MILES_LIGHT_READY == 'true' && 'miles-light' || 'miles-web'",
                         "persist-credentials: false", "contents: read", "checks: read", "statuses: read",
                         "actions: read", "pull-requests: read", '[[ "$BASE" =~ ^[a-f0-9]{40}$ ]]',
                         'git rev-list --first-parent "$GITHUB_SHA" | grep -Fx "$BASE"',
                         '--base "$BASE" --replay-to "$GITHUB_SHA"', 'count[\'replay_independent_notes\']',
                         "CONFLICTS: ${{ inputs.conflicts }}", "history+=(--conflicts)",
                         "ios/ci/check-test-plans.py --sources", "xctest-sources.json",
                         "baseline.json", "current.json", "retention-days: 7", "jobs.json",
                         'JOBS: ${{ inputs.compare_jobs }}', '--compare-jobs "${list[@]}"'):
            self.assertIn(required, workflow)
        for excluded in (": write", "secrets.", "ios/ci/test.sh", "xcodebuild", "pull_request:", "schedule:"):
            self.assertNotIn(excluded, workflow)

    def test_unknown_overlaps_cycles_and_duplicates(self):
        def task(name, **fields):
            return parallel.proposal({"id": name, **fields})
        a = task("a", files=["A.swift"], transactions=["write"], after=["b"])
        b = task("b", files=["B.swift"], transactions=["write"], after=["a"])
        self.assertEqual(parallel.compare(a, b)["risk"], "高")
        self.assertEqual(parallel.compare(a, b)["evidence"], "预计范围")
        self.assertEqual(parallel.compare(a, task("x"))["risk"], "中")
        self.assertEqual(parallel.suggest([a, b], [])["blocked"], {"a": ["b"], "b": ["a"]})
        with self.assertRaises(ValueError):
            parallel.report([a, a], {})

    def test_index_tracks_references_without_loading_code(self):
        index = sources.inventory({"ios/MilesWrite/App/View.swift": "struct Shelf { var store: Store }",
                                   "ios/MilesWrite/Storage/Store.swift": "struct Store { var shelf: Shelf }",
                                   "src/app/view.ts": "import {draw} from '../ink/draw'",
                                   "src/ink/draw.ts": "export function draw() {}"})
        self.assertEqual(sum(e["mutual"] for e in index["dependencies"]), 2)
        self.assertIn("src/app", [e["from"] for e in index["dependencies"]])
        self.assertEqual(index["implementations"]["draw"], {"src/ink/draw.ts"})

    def test_review_state_never_approves_or_conflates_issues(self):
        issue = {"number": 9, "title": "录音", "repository": {"nameWithOwner": "r"},
                 "comments": {"nodes": []}, "labels": {"nodes": []}, "assignees": {"totalCount": 0},
                 "timelineItems": {"nodes": [{"source": {"number": 7, "state": "MERGED",
                                                          "repository": {"nameWithOwner": "r"}}}]}}
        self.assertIn("核对", parallel.issue_status(issue)["status"])
        issue["comments"]["nodes"].append({"authorAssociation": "OWNER", "body": "等待真机验证"})
        self.assertEqual(parallel.issue_status(issue)["status"], "等待真机验证")
        pr = {"isDraft": False, "mergeable": "MERGEABLE", "reviewDecision": None,
              "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "PENDING"}}}]}}
        self.assertEqual(parallel.review_status(pr), "等待测试")
        pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"] = "SUCCESS"
        self.assertEqual(parallel.review_status(pr), "等待审查")

    def test_reference_is_a_hint_and_keeps_the_real_device_gate_separate(self):
        repo = {"nameWithOwner": "team/app"}
        raw = {"number": 9, "title": "录音", "repository": repo,
               "comments": {"nodes": [{"authorAssociation": "OWNER", "body": "  等待真机验证  "}]},
               "labels": {"nodes": []}, "assignees": {"totalCount": 0},
               "timelineItems": {"nodes": [None, {"source": None}, {"source": {}},
                   {"source": {"number": 7, "state": "OPEN", "repository": repo}},
                   {"source": {"number": 8, "state": "OPEN", "repository": {"nameWithOwner": "other/r"}}}]}}
        record = parallel.issue_status(raw)
        pr = dict(id="#7", target="main", source="github", files=["A.swift"], status="测试或检查失败")
        plan = parallel.proposal(dict(id="fix", files=["B.swift"], issues=["team/app#9"]))
        parallel.link_issues([pr, plan], [record])
        self.assertEqual(record["related_open"], [7])
        self.assertEqual(record["related_checks"], {"#7": "测试或检查失败"})
        self.assertEqual(record["status"], "等待真机验证")
        self.assertEqual(parallel.compare(pr, plan)["hints"], {"possible_issues": ["team/app#9"]})
        self.assertEqual(parallel.compare(pr, plan)["risk"], "中")
        pr["issues"] = ["team/app#9"]
        self.assertEqual(parallel.compare(pr, plan)["risk"], "高")
        self.assertEqual(parallel.compare(pr, plan)["hints"], {"issues": ["team/app#9"]})
        raw["timelineItems"] = {"pageInfo": {"hasPreviousPage": True}, "nodes": []}
        raw["comments"]["nodes"][0]["authorAssociation"] = "NONE"
        self.assertIn("记录不全", parallel.issue_status(raw)["status"])

    def test_timings_batch_dedup_and_log_extraction(self):
        start, end = "2026-01-01T00:00:00Z", "2026-01-01T01:00:00Z"
        checks = [{"context": "iOS 批量回归", "state": "SUCCESS", "createdAt": end,
                   "targetUrl": "run", "description": "通过 [1, 2]"}]
        row = {"created": start, "merged": end, "checks": checks, "files": ["ios/CHANGELOG.md"]}
        result = health.delivery([row, row], False)
        self.assertEqual((result["batches"], result["mean_members"]), (1, 2))
        self.assertEqual(result["concurrent"]["shared"], 1)
        self.assertEqual(result["concurrent"]["replay_independent_notes"], 0)
        self.assertEqual(result["lifetime_seconds"]["median"], 3600)
        self.assertIsNone(result["full_ratio"])
        data = ("0Z XCTest full: build\nReusing simulator DerivedData\n"
                "native-phase 模拟器编译 start=10.0 end=21.25 status=0\n"
                "合计核对 19 项，实际通过 18 项，跳过 1 项")
        self.assertEqual(health.log_metrics(data), dict(scope="full", warm_build_seconds=11.25,
                                                         total=19, passed=18, skipped=1))

    def test_xctest_clock_waits_are_paired_per_case_without_retaining_screen_text(self):
        start = "1Z Test Case '-[MilesWriteUITests.HomeTests testNote]' started.\n"
        idle = "2Z     t =  23.27s   Wait for bar.miles.MilesWrite to idle\n"
        stalled = "2Z    t =  83.48s App animations complete notification not received, will attempt to continue.\n"
        end = "2Z Test Case '-[MilesWriteUITests.HomeTests testNote]' passed (90.396 seconds).\n"
        data = start + idle + stalled + "2Z t = 84.0s Tap secret document\n" + end
        result = health.log_metrics(data + "iPad 核对 587 项，通过 586 项，跳过 1 项\n")
        self.assertEqual(result, dict(total=587, passed=586, skipped=1,
                                     animation_waits=[dict(case="HomeTests/testNote", case_seconds=90.396,
                                                           intervals=1, seconds=60.21)]))
        for other in (idle + start + stalled + end, start + idle + stalled,
                      start + idle + "2Z t = 24.5s Tap key\n" + stalled + end,
                      start + idle + stalled + end.replace("testNote", "testNew")):
            self.assertEqual(health.log_metrics(other), {})
        # Preserve repeated invocations, drop unmatched ends and partial cases.
        normal = start + "2Z t = 1s Tap secret document\n" + end.replace("90.396", "1.5")
        rows = health.log_metrics(normal + data + end + start, include_cases=True)["ui_cases"]
        self.assertEqual(rows, [dict(case="HomeTests/testNote", case_seconds=1.5, intervals=0, seconds=0),
                                *result["animation_waits"]])
        self.assertNotIn("secret", json.dumps(rows))
        combined = "iPad 核对 3 项，通过 3 项，跳过 0 项\n合计核对 7 项，实际通过 6 项，跳过 1 项"
        self.assertEqual(health.log_metrics(combined), dict(total=7, passed=6, skipped=1))

    def test_batch_queue_snapshot_is_not_a_completed_wait_or_a_test_receipt(self):
        def stamp(sec):
            return f"2026-01-01T00:00:{sec:02d}Z"

        step = dict(name="验证临时组合，按需定位失败", status="completed", conclusion="success",
                    started_at=stamp(14), completed_at=stamp(37))
        job = dict(name="native", workflow_name="iOS 自动批量回归", run_id=77, run_attempt=1,
                   runner_id=1, status="completed", conclusion="success", steps=[step],
                   created_at=stamp(1), started_at=stamp(10), completed_at=stamp(40))
        queued = dict(job, runner_id=0, status="queued", conclusion=None, started_at=stamp(1), completed_at=None)
        log = ("iPad 核对 10 项，通过 10 项，跳过 0 项\n"
               "Test Suite 'MilesWriteUITests.xctest' started at 2026-01-01 08:00:15.100.\n"
               "Test Suite 'MilesWriteUITests.xctest' passed at 2026-01-01 08:00:36.500.")
        calls = [json.dumps(queued), json.dumps(job), json.dumps(dict(job, conclusion="failure",
                 steps=[dict(step, conclusion="skipped")])), json.dumps(dict(job, steps=[step, step]))]
        with patch.object(subprocess, "check_output", side_effect=calls), patch.object(health, "job_text", return_value=log):
            rows = health.compare_jobs(["1", "2", "3", "4"],
                                       clock=lambda: health.datetime.fromisoformat("2026-01-01T00:00:41+00:00"))["jobs"]
        self.assertNotIn("wait_seconds", rows["1"])
        self.assertNotIn("run_seconds", rows["1"])
        self.assertEqual(rows["1"]["queued_so_far_seconds"], 40)
        self.assertEqual(rows["1"]["observed_at"], "2026-01-01T00:00:41+00:00")
        self.assertEqual([rows["2"][k] for k in ("wait_seconds", "run_seconds", "before_step_seconds",
                          "validation_step_seconds", "after_step_seconds", "ui_seconds")], [9, 30, 4, 23, 3, 21.4])
        self.assertTrue(rows["2"]["batch"])
        self.assertNotIn("total", rows["2"])
        for key in ("3", "4"):
            self.assertNotIn("validation_step_seconds", rows[key])
        self.assertNotIn("ui_seconds", rows["3"])
        with patch.object(subprocess, "check_output", return_value=json.dumps(job)), \
                patch.object(health, "job_text", return_value=log.replace("passed", "failed")):
            failed = health.compare_jobs(["1"])["jobs"]["1"]
            self.assertEqual(failed["status"], "success")
            self.assertNotIn("ui_seconds", failed)
            self.assertNotIn("total", failed)
        with patch.object(subprocess, "check_output", return_value=json.dumps(dict(job, workflow_name="other"))):
            with self.assertRaises(ValueError):
                health.compare_jobs(["1"])

    def test_flow_groups_never_mix_attempts_or_retain_browser_log_text(self):
        passed = ["Verify shared resources", "Check the current and previous renderers in parallel",
                  "Verify offline editing and home in isolated browser contexts"]
        job = dict(steps=[dict(name=n, conclusion="success") for n in passed])
        log = "private-value\n" + "".join(f"99Z {engine} {phase} elapsed ms 122\n"
                for engine in ("chromium", "webkit") for phase in ("launch", "home", "smoke"))
        metrics = health.web_metrics(job, log)
        self.assertNotIn("private", str(metrics))
        self.assertEqual(metrics["browser_mode"], "combined")
        self.assertEqual(len(metrics["browser_ms"]), 6)
        self.assertNotIn("browser_ms", health.web_metrics(job, log + log))
        shared = health.web_metrics(dict(steps=job["steps"][:1]), "四项共享资源检查通过，无需复制依赖树。")
        self.assertEqual(shared, dict(scope="shared", preparation="minimal"))
        row = dict(name="ui-peer", run=5, attempt=1, status="success", wait_seconds=5, run_seconds=60)
        rows = {"1": dict(row, ui_seconds=9), "2": dict(row, name="simulator"),
                "3": dict(row, attempt=2, expired=True), "4": dict(row, status="failure")}
        data = health.flow_metrics(rows, [dict(jobs=["1", "2"], ui_seconds=4),
                                          dict(jobs=["3", "2"], ui_seconds=12)])
        self.assertEqual(data["same_attempt_ui_overlap_seconds"]["median"], 4)
        self.assertEqual((data["peer_jobs"], data["expired"], data["peer_unclassified"]), (3, 1, 1))

    def test_small_samples_report_range_without_repeating_max_as_p90(self):
        self.assertIsNone(health.distribution([])["min"])
        self.assertEqual(health.distribution([9, 1, 4]), dict(samples=3, median=4, min=1, max=9, p90=None))
        self.assertEqual(health.distribution(list(range(1, 11)))["p90"], 9)

    def test_job_and_xctest_intersections_respect_gaps_and_missing_evidence(self):
        def job(runner, status="completed"):
            return json.dumps(dict(run_id=77, run_attempt=2, name="simulator", status=status,
                                   conclusion="success" if status == "completed" else None,
                                   runner_id=runner, created_at="2026-01-01T00:00:00Z",
                                   started_at="2026-01-01T00:00:10Z", completed_at="2026-01-01T00:03:10Z")).encode()

        def suite(left, right):
            name = "99Z Test Suite 'MilesWriteUITests.xctest' "
            return (f"{name}started at 2026-01-01 08:00:{left}.\n"
                    f"{name}passed at 2026-01-01 08:00:{right}.\n")

        shared = suite("30.100", "50.000").encode()
        first = (suite("15", "35") + suite("45", "55")).encode()
        results = [job(1), first, job(2), shared, job(3), b"no timestamps", job(0, "queued")]
        with patch.object(subprocess, "check_output", side_effect=results):
            data = health.compare_jobs(["1", "2", "1", "3", "4"])
        self.assertEqual(data["jobs"]["1"]["ui_seconds"], 30)
        self.assertNotIn("wait_seconds", data["jobs"]["4"])
        self.assertEqual([p["ui_seconds"] for p in data["pairs"]], [9.9, None, None])
        self.assertEqual(data["pairs"][0]["job_seconds"], 180)
        self.assertNotIn("no timestamps", json.dumps(data))
        with patch.object(subprocess, "check_output", side_effect=[job(1), first, job(1), shared]):
            self.assertIsNone(health.compare_jobs(["1", "2"])["pairs"][0]["ui_seconds"])
        full = suite("15", "35")
        for log in ("", full.splitlines()[0], full * 2, full.replace("passed", "failed"),
                    suite("55", "15"), suite("invalid", "15")):
            self.assertIsNone(health.ui_intervals(log))
        with self.assertRaises(ValueError):
            health.compare_jobs(["1", "../logs"])

    def test_job_logs_stay_in_a_pipe_across_cli_versions(self):
        times = json.dumps(dict(created_at="2026-01-01T00:00:00Z", started_at="2026-01-01T00:01:00Z",
                                completed_at="2026-01-01T00:03:00Z")).encode()
        raw = b"\x1b[31mprivate input\x1b[0m\n0Z \x1b[32mXCTest full: \x1b[0mbuild\n"
        legacy = subprocess.CalledProcessError(1, [], stderr=b"unknown flag: --allow-escape-sequences")
        for responses in ([times, raw], [times, legacy, raw]):
            with patch.object(subprocess, "check_output", side_effect=responses) as call:
                self.assertEqual(health.simulator_job(2, "3"), dict(number=2, job="3", scope="full",
                                                                   wait_seconds=60, run_seconds=120))
                self.assertIn("--allow-escape-sequences", call.call_args_list[1].args[0])
                for cmd in call.call_args_list[1:]:
                    self.assertEqual(cmd.kwargs["stderr"], subprocess.PIPE)
        denied = subprocess.CalledProcessError(1, [], stderr=b"unauthorized")
        with patch.object(subprocess, "check_output", side_effect=[times, denied]) as call:
            self.assertTrue(health.simulator_job(2, "3")["unavailable"])
            self.assertEqual(call.call_count, 2)

    def test_github_rejects_mismatched_history_and_ignores_forks(self):
        row = {"merge": "new", "number": 5}
        with patch.object(health, "github", return_value={"p0": {"mergeCommit": {"oid": "old"}}}):
            health.enrich([row])
        self.assertNotIn("created", row)
        with patch.object(parallel, "connection", return_value=[{"isCrossRepository": True}]):
            self.assertEqual(list(parallel.open_prs("base")), [])

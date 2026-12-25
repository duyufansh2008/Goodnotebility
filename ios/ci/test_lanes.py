"""Offline tests for CLI routing/evidence, not a substitute for XCTest or an Apple SDK."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import failure_summary
from xctest_sources import source_map

CI = Path(__file__).resolve().parent


class TestLanes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        ci = self.root / "ios/ci"
        ci.mkdir(parents=True)
        shutil.copy2(CI / "test.sh", ci)
        shutil.copy2(CI / "smoke-tests.txt", ci)
        shutil.copy2(CI / "full-test-evidence.py", ci)
        for script in ("parallel_gate.py", "offline_gate.py", "sim_products.py", "failure_summary.py"):
            shutil.copy2(CI / script, ci)
        # Replace only the Xcode project inventory. Run the real selection and log validation.
        (ci / "test_shards.py").write_text("""
import json, os
def partition():
    return {"fixture": {"expected": json.loads(os.environ["FIXTURE_METHODS"])}}
def digest(value):
    raise AssertionError("not a promotion")
def read_json(path):
    return json.loads(path.read_text())
""")
        self.trace = self.root / "args"
        self.output = self.root / "outputs"
        self.unit = "Test Case '-[MilesWriteTests.AssistantTests testOne]' passed (0.006 seconds)."
        self.ui = "Test Case '-[MilesWriteUITests.HomeTests testOpen]' passed (48.705 seconds)."
        self.env = dict(os.environ, PATH=f"{self.root}:{os.environ['PATH']}",
                        MILES_ADAPTIVE="", FIXTURE_METHODS=json.dumps(["MilesWriteTests/AssistantTests/testOne",
                                                                       "MilesWriteUITests/HomeTests/testOpen"]),
                        MILES_SIM_POOL="", MILES_SIMULATOR_CACHE="", MILES_PACKAGE_CACHE_PATH="", GITHUB_STEP_SUMMARY="",
                        GITHUB_OUTPUT=str(self.output), TRACE=str(self.trace), TEST_LOG=f"{self.unit}\n{self.ui}",
                        GITHUB_REPOSITORY="test/app", COMMIT="a" * 40)
        self.stub("git", '''printf '%s\\n' "$COMMIT"''')
        self.stub("xcrun", '''case "$1 $2" in
"simctl list") printf '%s\\n' '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-17-9":[{"name":"iPad","udid":"old"}],"com.apple.CoreSimulator.SimRuntime.iOS-17-10":[{"name":"iPad","udid":"preferred"}]}}';;
"xcresulttool get") if [ -n "${FAILURE_COUNTS:-}" ]; then echo "$FAILURE_COUNTS"; exit 0; fi
    passed=${PASSES:-2}; skipped=${SKIPPED:-0}
    printf '{"result":"Passed","failedTests":0,"expectedFailures":0,"passedTests":%s,"skippedTests":%s,"totalTestCount":%s}\\n' "$passed" "$skipped" "$((passed+skipped))";;
*) echo "unexpected: $*" >&2; exit 9;;
esac''')
        self.stub("xcodebuild", '''printf '%s\\n' "$@" > "$TRACE"
echo "build evidence"
printf '%s\\n' "$TEST_LOG"
exit "${BUILD_EXIT:-0}"''')

    def stub(self, name, shell):
        p = self.root / name
        p.write_text("#!/bin/sh\nset -eu\n" + shell + "\n")
        p.chmod(0o755)

    def call(self, script, *args, **env):
        return subprocess.run([str(script), *args], cwd=self.root, env={**self.env, **env},
                              text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def lane(self, name, **env):
        return self.call(self.root / "ios/ci/test.sh", name, **env)

    def test_smoke_uses_real_current_selectors_without_ui_tour(self):
        run = self.lane("smoke", PASSES="8")
        self.assertEqual(run.returncode, 0, run.stdout)
        args = self.trace.read_text().splitlines()
        self.assertIn("platform=iOS Simulator,id=preferred", args)
        selectors = [arg for arg in args if arg.startswith("-only-testing:")]
        self.assertEqual(len(set(selectors)), 8)
        sources = source_map(CI.parent / "MilesWriteTests")
        for selector in selectors:
            target, suite, method = selector.removeprefix("-only-testing:").split("/")
            self.assertEqual(target, "MilesWriteTests")
            self.assertIn(f"func {method}(", sources[f"{suite}/{method}()"].read_text())

    def test_missing_tests_and_build_failure_cannot_turn_green(self):
        for count in ["0", "7"]:
            self.assertNotEqual(self.lane("smoke", PASSES=count).returncode, 0)
        self.assertNotEqual(self.lane("full", PASSES="0").returncode, 0)
        run = self.lane("full", BUILD_EXIT="65")
        self.assertEqual(run.returncode, 65)
        out = self.output.read_text().splitlines()[-1].removeprefix("dir=")
        self.assertIn("build evidence", (self.root / out / "xcodebuild.log").read_text())

    def test_failed_xctest_preserves_first_assertion_and_counts_without_values(self):
        summary = self.root / "report"
        self.stub("xcodebuild", '''while [ "$1" != -resultBundlePath ]; do shift; done
mkdir "$2"
printf '%s\\n' "$TEST_LOG"
exit 65''')
        counts = dict(passedTests=8, failedTests=1, skippedTests=0)
        log = ("CHHapticPattern.mm:509 patternForKey:error:\n"
               "/private/scratch/Reading.swift:65: error: -[MilesWriteTests.BoardTests testPage] : "
               "XCTUnwrap failed: private-value\n"
               "Reading.swift:70: error: -[MilesWriteTests.BoardTests testPage] : XCTAssertEqual failed\n")
        run = self.lane("full", TEST_LOG=log, GITHUB_STEP_SUMMARY=str(summary),
                        FAILURE_COUNTS=json.dumps(dict(counts, testFailures=["private-value"])))
        self.assertEqual(run.returncode, 65, run.stdout)
        out = self.root / self.output.read_text().strip().removeprefix("dir=")
        raw = (out / "failure-summary.json").read_text()
        first = "Reading.swift:65 MilesWriteTests.BoardTests testPage XCTUnwrap"
        self.assertEqual(json.loads(raw), dict(suite="full", phase="编译与执行", exitCode=65, firstFailure=first,
                                               bundles={"Test.xcresult": counts}))
        self.assertIn(first, summary.read_text())
        self.assertIn("失败 1 项", summary.read_text())
        self.assertNotIn("private", raw + summary.read_text())
        self.assertFalse((out / "full-test-evidence.json").exists())

    def test_failed_stages_keep_identifiers_even_with_unreadable_bundles(self):
        for name, log in (("Priority", "priority"), ("Test", "lane-0"), ("Settings", "settings"), ("Peer", "peer")):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp, \
                    patch.dict(os.environ, GITHUB_STEP_SUMMARY=""), \
                    patch.object(subprocess, "check_output", side_effect=subprocess.TimeoutExpired("xcrun", 5)):
                out = Path(tmp)
                (out / (name + ".xcresult")).mkdir()
                (out / (log + ".log")).write_text(self.ui.replace(" passed ", " failed "))
                failure_summary.report(out, "full", "编译与执行", 65)
                data = json.loads((out / "failure-summary.json").read_text())
                self.assertEqual(data["firstFailure"], "MilesWriteUITests.HomeTests testOpen")
                self.assertEqual(data["bundles"], {name + ".xcresult": None})

    def test_compiler_and_selection_failures_do_not_require_a_bundle(self):
        run = self.lane("full", TEST_LOG="/tmp/CanvasSaving.swift:103:28: error: example", BUILD_EXIT="65")
        self.assertEqual(run.returncode, 65)
        out = self.root / self.output.read_text().strip().removeprefix("dir=")
        record = json.loads((out / "failure-summary.json").read_text())
        self.assertEqual(record["firstFailure"], "CanvasSaving.swift:103:28")
        self.assertEqual(record["bundles"], {})
        (self.root / "ios/ci/pr_tests.py").write_text("raise SystemExit(4)\n")
        self.assertEqual(self.lane("changed").returncode, 4)
        out = self.root / self.output.read_text().splitlines()[-1].removeprefix("dir=")
        record = json.loads((out / "failure-summary.json").read_text())
        self.assertIsNone(record["firstFailure"])
        self.assertEqual(record["phase"], "选择测试")

    def test_diagnostic_failure_preserves_original_exit_code(self):
        (self.root / "ios/ci/failure_summary.py").write_text("raise SystemExit(3)\n")
        run = self.lane("full", BUILD_EXIT="65")
        self.assertEqual(run.returncode, 65)
        self.assertIn("无法生成失败摘要", run.stdout)

    def test_full_evidence_requires_observed_passes_from_both_targets(self):
        for log in [self.unit, self.ui, self.unit + "\n" + self.ui.replace(" passed ", " skipped "),
                    self.unit + "\ninfo: " + self.ui, self.unit + "\n" + self.unit,
                    "\n".join([self.unit, self.ui, self.unit]), self.unit + "\n" + self.ui.replace("testOpen", "testOther")]:
            with self.subTest(log=log):
                self.assertNotEqual(self.lane("full", TEST_LOG=log).returncode, 0)
        self.assertNotEqual(self.lane("full", PASSES="3").returncode, 0)
        run = self.lane("full")
        self.assertEqual(run.returncode, 0, run.stdout)
        out = self.output.read_text().splitlines()[-1].removeprefix("dir=")
        proof = json.loads((self.root / out / "full-test-evidence.json").read_text())
        self.assertEqual(proof["commit"], self.env["COMMIT"])
        self.assertEqual(proof["distinctPassedXCTestCasesObserved"], {"MilesWriteTests": 1, "MilesWriteUITests": 1})
        self.assertEqual(proof["xcresult"]["failedTests"], 0)

    def test_serial_summary_names_only_the_allowed_probe(self):
        widget = "MilesWriteTests/SettingsTests/testRecentWidgetReusesOnlyUnchangedProtectedPublication"
        summary = self.root / "report"
        methods = json.loads(self.env["FIXTURE_METHODS"]) + [widget]
        probe = "Test Case '-[MilesWriteTests.SettingsTests " + widget.split("/")[-1] + "]' skipped (0.1 seconds)."
        log = self.env["TEST_LOG"] + "\n" + probe
        result = self.lane("full", FIXTURE_METHODS=json.dumps(methods), TEST_LOG=log,
                           SKIPPED="1", GITHUB_STEP_SUMMARY=str(summary))
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(widget, summary.read_text())
        self.assertIn("未运行 " + widget, summary.read_text())
        self.assertIn("通过 2 项，跳过 1 项", summary.read_text())
        swapped = log.replace("testOpen]' passed", "testOpen]' skipped").replace("Publication]' skipped", "Publication]' passed")
        self.assertNotEqual(self.lane("full", FIXTURE_METHODS=json.dumps(methods), TEST_LOG=swapped,
                                     SKIPPED="1").returncode, 0)

    def test_missing_simulator_environment_is_reported_and_blocks_success(self):
        summary = self.root / "report"
        case = "MilesWriteUITests.SettingsNavigationTests testLocalHistoryRestoresAnIndependentCopyWithoutOverwritingTheNotebook"
        methods = ["MilesWriteTests/AssistantTests/testOne", case.replace(".", "/").replace(" ", "/")]
        skip = f"Test Case '-[{case}]' skipped (0.001 seconds)."
        log = f"{self.unit}\nSIMULATOR_UDID missing, skipped: private-value\n{skip}"
        run = self.lane("full", TEST_LOG=log, PASSES="1", SKIPPED="1", FIXTURE_METHODS=json.dumps(methods),
                        GITHUB_STEP_SUMMARY=str(summary))
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("unexpected skipped test", run.stdout)
        self.assertIn(f"未运行（XCTest 跳过） `{case}`", summary.read_text())
        self.assertNotIn("private-value", summary.read_text())
        out = self.root / self.output.read_text().strip().removeprefix("dir=")
        record = json.loads((out / "failure-summary.json").read_text())
        self.assertEqual(record["skippedCases"], [case])
        self.assertIsNone(record["firstFailure"])
        self.assertFalse((out / "full-test-evidence.json").exists())

    def test_cached_full_keeps_results_and_deletes_only_the_current_device_on_failure(self):
        device = "01234567-1234-5678-90AB-0123456789AB"
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
        devices = {"devices": {runtime: [{"name": "iPad Pro 13-inch (M4)", "deviceTypeIdentifier": "ipad"}]}}
        runtimes = {"runtimes": [{"identifier": runtime, "buildversion": "24C64", "isAvailable": True}]}
        self.stub("xcrun", '''case "$1 $2" in
"simctl list") if [ "$3" = runtimes ]; then echo "$RUNTIMES"; else echo "$DEVICES"; fi;;
"simctl create") echo "$DEVICE";;
"simctl shutdown"|"simctl delete") echo "$2 $3" >> "$TRACE";;
"xcresulttool get") echo '{"result":"Passed","failedTests":0,"passedTests":2,"skippedTests":0,"totalTestCount":2,"expectedFailures":0}';;
*) exit 9;;
esac''')
        (self.root / "ios/ci/cached_xcodebuild.py").write_text('''
import os, sys
with open(os.environ["TRACE"], "w") as trace:
    print(*sys.argv[1:], sep="\\n", file=trace)
print(os.environ["TEST_LOG"])
sys.exit(int(os.environ["BUILD_EXIT"]))
''')
        for status in (0, 65):
            run = self.lane("full", MILES_SIMULATOR_CACHE=str(self.root / "cache"), DEVICE=device,
                            GITHUB_RUN_ID="7", GITHUB_RUN_ATTEMPT="1", DEVICES=json.dumps(devices),
                            RUNTIMES=json.dumps(runtimes), BUILD_EXIT=str(status))
            self.assertEqual(run.returncode, status, run.stdout)
            args = self.trace.read_text().splitlines()
            self.assertEqual(args[:2], ["--simulator", device])
            self.assertEqual(args[-2:], ["shutdown " + device, "delete " + device])
            self.assertIn("-skip-testing:MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse", args)
            evidence = self.root / self.output.read_text().splitlines()[-1].removeprefix("dir=")
            self.assertEqual((evidence / "full-test-evidence.json").exists(), status == 0)
            self.assertEqual((evidence / "failure-summary.json").exists(), status != 0)

    def test_live_ocr_not_part_of_the_release_gate(self):
        test = "testLivePaddleModelsAndVerifiedCacheReuse"
        self.assertIn(f"func {test}(", source_map(CI.parent / "MilesWriteTests")[f"SearchTests/{test}()"].read_text())
        selector = f"MilesWriteTests/SearchTests/{test}"
        self.assertEqual(self.lane("full", PASSES="2").returncode, 0)
        full = self.trace.read_text()
        self.assertIn(f"-skip-testing:{selector}", full)
        self.assertNotIn("-only-testing", full)
        self.assertEqual(self.lane("ocr", PASSES="1").returncode, 0)
        self.assertIn(f"-only-testing:{selector}", self.trace.read_text())
        self.assertNotEqual(self.lane("ocr", PASSES="0").returncode, 0)
        self.assertNotEqual(self.lane("unknown").returncode, 0)

    def test_tag_requires_same_sha_trusted_main_and_executed_full_step(self):
        run = {"id": 7, "run_attempt": 2, "head_branch": "main", "head_sha": self.env["COMMIT"],
               "event": "push", "conclusion": "success", "head_repository": {"full_name": "test/app"}}
        step = {"name": "Record verified full iPad XCTest", "conclusion": "success"}
        job = {"name": "simulator", "conclusion": "success", "status": "completed",
               "head_sha": run["head_sha"], "head_branch": "main", "run_id": 7, "run_attempt": 2, "steps": [step]}
        without_attempt = {key: val for key, val in job.items() if key != "run_attempt"}
        self.stub("gh", '''case "$2" in
"repos/test/app/actions/workflows/ios.yml/runs?"*) printf '%s' "$RUNS";;
"repos/test/app/actions/runs/7/attempts/2/jobs?per_page=100") printf '%s' "$JOBS";;
*) exit 1;;
esac''')
        for candidate, result, expected in [
            (run, job, "7"), (run, without_attempt, "7"),
            ({**run, "head_sha": "b" * 40}, job, ""),
            ({**run, "event": "pull_request"}, job, ""), ({**run, "head_branch": "topic"}, job, ""),
            ({**run, "head_repository": {"full_name": "fork/app"}}, job, ""),
            (run, {**job, "steps": [{**step, "conclusion": "skipped"}]}, ""),
            (run, {**job, "conclusion": "failure"}, ""), (run, {**job, "steps": []}, ""),
            *[(run, {**job, key: val}, "") for key, val in [
                ("head_sha", "b" * 40), ("head_branch", "topic"), ("run_id", 8),
                ("status", "in_progress"), ("run_attempt", 1), ("run_attempt", None),
                ("run_attempt", "2"), ("run_attempt", True)]],
            *[(run, {k: v for k, v in job.items() if key != k}, "")
              for key in ("head_sha", "head_branch", "run_id", "status")],
        ]:
            with self.subTest(candidate=candidate, result=result):
                proof = self.call(CI / "main-test-proof.sh", RUNS=json.dumps({"workflow_runs": [candidate]}),
                                  JOBS=json.dumps({"jobs": [result]}))
                self.assertEqual(proof.returncode, 0, proof.stdout)
                self.assertEqual(self.output.read_text().splitlines()[-1], f"run={expected}")
        self.stub("gh", "exit 1")
        self.assertEqual(self.call(CI / "main-test-proof.sh").returncode, 0)
        self.assertEqual(self.output.read_text().splitlines()[-1], "run=")


if __name__ == "__main__":
    unittest.main()

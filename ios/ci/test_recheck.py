import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import recheck
import recheck_products as products


class Recheck(unittest.TestCase):
    def test_sync_includes_every_offline_install_and_rollback_case_once(self):
        filters, expected = recheck.selection("sync")
        transactions = "MilesWriteTests/StorageTransactionTests"
        self.assertEqual(filters.count(transactions), 1)
        cases = {case for part in recheck.partition().values() for case in part["expected"]
                 if case.startswith(transactions + "/")}
        self.assertIn(transactions + "/testInvalidRemoteCheckpointDoesNotCreateHistoryOrRenameTheNotebook", cases)
        self.assertIn(transactions + "/testConcurrentCheckpointDuringSyncIndexCommitRestoresNameAndPreservesNewerBytes",
                      cases)
        self.assertEqual({case for case in expected if case.startswith(transactions + "/")}, cases)
        self.assertIn("MilesWriteTests/CloudTests", filters)
        self.assertIn("MilesWriteTests/DriveV2ReplayTests", filters)

    def test_compilation_cache_requires_capacity_and_is_local(self):
        with tempfile.TemporaryDirectory() as td:
            derived = Path(td) / "DerivedData"
            self.assertFalse(products.compilation_cache(derived, 23, 90))
            self.assertFalse(products.compilation_cache(derived, 40, 59))
            cache = derived.parent / "FocusedCompilationCache.noindex"
            self.assertFalse(cache.exists())
            flags = products.compilation_cache(derived, 24, 60)
            self.assertIn("COMPILATION_CACHE_CAS_PATH=" + str(cache), flags)
            self.assertIn("COMPILATION_CACHE_REMOTE_SERVICE_PATH=", flags)
            self.assertIn("COMPILATION_CACHE_ENABLE_PLUGIN=NO", flags)
            self.assertEqual(products.compilation_cache(derived, 40, 80), flags)

    def test_review_slots_share_only_local_compiler_entries(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve() / "review/Xcode-27C47"
            def cache(path):
                return products.compilation_cache(path / "DerivedData", 30, 95)
            normal = cache(root / "slot-3/simulator")
            self.assertTrue((root / "simulator/FocusedCompilationCache.noindex").is_dir())
            self.assertEqual(cache(root / "simulator"), normal)
            self.assertNotEqual(cache(root / "device"), normal)
            self.assertNotEqual(cache(root.parents[1] / "main/Xcode-27C47/simulator"), normal)

    def test_only_known_offline_cases_and_no_overlaps(self):
        choices = ["smoke", "editor", "shelf", "home", "settings", "writing",
                   "tutor-ui", "page-ui", "ink-ui", "export-ui", "ink", "assistant", "sync", "documents", "pair", "performance"]
        workflow = (Path(__file__).resolve().parents[2] / ".github/workflows/ios-recheck.yml").read_text()
        self.assertIn("options: [" + ", ".join(choices + ["dependencies", "dependencies-1", "dependencies-2"]) + "]", workflow)
        self.assertIn("needs.plan.outputs.execute == 'true'", workflow)
        self.assertNotIn("contents: write", workflow)
        self.assertNotIn("package.sh", workflow)
        self.assertIn("ios/ci/test.sh focused", workflow)
        for suite in choices:
            filters, expected = recheck.selection(suite)
            self.assertTrue(filters and expected)
            self.assertFalse(any("testLivePaddle" in case for case in expected))
        self.assertEqual(recheck.selection("editor")[1], {recheck.EDITOR, recheck.TEXT_EDITOR})
        self.assertEqual(len(recheck.selection("shelf")[1]), 3)
        self.assertEqual(recheck.selection("pair")[1], set(recheck.PAIR))
        self.assertEqual(recheck.selection("performance")[1], set(recheck.PERFORMANCE))
        self.assertIn("TEST_RUNNER_MILESWRITE_BENCHMARKS:", workflow)
        self.assertEqual(len(recheck.selection("smoke")[1]), 8)
        self.assertEqual(recheck.selection("writing")[0], ["MilesWriteUITests/WritingTests"])
        for invalid in ("", "ocr", "full", "-only-testing:foo"):
            with self.assertRaises(ValueError):
                recheck.selection(invalid)

    def test_focus_failures_offer_exact_rechecks_without_quoting_values(self):
        import failure_summary
        for suite, size in (("tutor-ui", 1), ("page-ui", 3), ("ink-ui", 2), ("export-ui", 2)):
            cases = recheck.selection(suite)[1]
            self.assertEqual(len(cases), size)
            for case in cases:
                self.assertEqual(recheck.diagnostic(case), suite)
        tutor = recheck.selection("tutor-ui")[1]
        for suite in ("settings", "assistant"):
            self.assertTrue(tutor.isdisjoint(recheck.selection(suite)[1]))
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, GITHUB_STEP_SUMMARY=""):
            out = Path(tmp)
            case = next(iter(tutor)).replace("/", ".", 1).replace("/", " ")
            (out / "priority.log").write_text(
                f"/tmp/Tutor.swift:47: error: -[{case}] : XCTAssertTrue failed: private-value\n"
                f"Test Case '-[{case}]' failed (8.21 seconds).\n")
            failure_summary.report(out, "full", "编译与执行", 65)
            raw = (out / "failure-summary.json").read_text()
            self.assertNotIn("private", raw)
            record = json.loads(raw)
            self.assertEqual(record["diagnostic"], "tutor-ui")
            self.assertEqual(record["failureSeconds"], 8.21)

    def test_performance_requires_all_scenarios_and_only_numeric_samples(self):
        with tempfile.TemporaryDirectory() as td:
            out = Path(td)
            log = out / "xcodebuild.log"
            line = 'native-benchmark-v1 %s {"elapsedMS":0.123}\n'
            valid = "".join(line % name for name in recheck.SCENARIOS - {"frames", "pan"})
            valid += 'native-benchmark-v1 frames {"intervalMS":[16.7],"targetMS":[16.7]}\n'
            valid += 'native-benchmark-v1 pan {"operations":1,"elapsedMS":64}\n'
            for invalid in (line % "resume", valid + line % "unknown",
                            valid.replace('"operations":1', '"operations":2'),
                            valid.replace('"intervalMS":[16.7]', '"intervalMS":[]'),
                            valid.replace("0.123", "NaN"), valid.replace("0.123", '"personal"'),
                            valid.replace("elapsedMS", "file")):
                log.write_text(invalid)
                with self.assertRaises(ValueError):
                    recheck.performance(out, "a" * 40)
                self.assertFalse((out / "performance.json").exists())
            log.write_text("Unrelated diagnostic\n" + valid)
            recheck.performance(out, "a" * 40)
            result = json.loads((out / "performance.json").read_text())
            self.assertEqual(len(result["samples"]), len(recheck.SCENARIOS))
            self.assertNotIn("Unrelated diagnostic", str(result))

    def test_exact_method_and_summary_required(self):
        with tempfile.TemporaryDirectory() as td:
            out = Path(td)
            log = out / "xcodebuild.log"
            passed = "Test Case '-[MilesWriteUITests.SettingsNavigationTests testFilesTutorialAndJournalReturnToBoard]' passed (2.1 seconds).\n"
            summary = out / "summary.json"
            data = dict(result="Passed", skippedTests=0, passedTests=1, failedTests=0)
            summary.write_text(json.dumps(data))
            for wrong in ("", passed * 2, passed.replace("testFiles", "testSomething"), "info: " + passed):
                log.write_text(wrong)
                with self.assertRaises(ValueError):
                    recheck.verify(out, {recheck.EDITOR})
            log.write_text(passed)
            recheck.verify(out, {recheck.EDITOR})
            summary.write_text(json.dumps(dict(data, skippedTests=1)))
            with self.assertRaises(ValueError):
                recheck.verify(out, {recheck.EDITOR})

    def test_cache_is_bound_to_checkout_packages_plan_and_every_product(self):
        sha = "a" * 40
        with tempfile.TemporaryDirectory() as td, patch.dict(os.environ, GITHUB_SHA=sha), \
             patch.object(products.subprocess, "check_output", return_value=sha), \
             patch.object(products.subprocess, "run"), patch.object(products, "validate_products"):
            root = Path(td).resolve()
            folder = root / "Build/Products"
            folder.mkdir(parents=True)
            app = folder / "fixture.app"
            app.mkdir()
            binary = app / "fixture"
            plan = folder / "current.xctestrun"
            state = root / "SourcePackages/workspace-state.json"
            state.parent.mkdir()
            for path in (binary, plan, state):
                path.write_text("original")
            self.assertIsNone(products.lookup(root))
            products.remember(root)
            self.assertEqual(products.lookup(root), plan)
            with patch.dict(os.environ, GITHUB_SHA="b" * 40, RECHECK_SHA=sha):
                self.assertEqual(products.lookup(root), plan)
            with patch.dict(os.environ, RECHECK_SHA="b" * 40):
                self.assertIsNone(products.lookup(root))
            for path in (binary, plan, state):
                path.write_text("rewritten")
                self.assertIsNone(products.lookup(root))
                path.write_text("original")
            binary.chmod(binary.stat().st_mode | 0o100)
            self.assertIsNone(products.lookup(root))
            with patch.dict(os.environ, GITHUB_SHA="b" * 40):
                self.assertIsNone(products.lookup(root))
            (app / "outside").symlink_to(state)
            with self.assertRaises(ValueError):
                products.lookup(root)

"""Offline fixtures for exact-merge PR routing; no Apple SDK, compilation or simulator."""
from pathlib import Path
import re
import shutil
import subprocess
import unittest

import pr_tests as route
import test_lanes   # Its fake xcodebuild/xcrun are just executable log fixtures.

CI = Path(__file__).resolve().parent
AI = "ios/MilesWrite/Assistant/TutorWeb.swift"
CORE = [
    "BoardTests/testFirstOpenThenSaveAndReopen",
    "BoardTests/testMissingPrimaryIsNotAnEmptyNotebookAndRecoveryPreservesPDFAndInk",
    "BoardTests/testAutosaveCheckpointsRestoredPageInkBeforeNewStrokes",
    "InkModelTests/testLiftPreservesPreviewFootprintAndTiltAfterReload",
    "CloudTests/testSimultaneousEditRequiresBoundExplicitDecision",
    "SearchTests/testWarmIndexRespectsRecordingAndArchivePrivacy",
    "TutorContextTests/testOverwriteRequiresSeparateConsent",
    "InteropTests/testChunkedArchiveRoundTripAndMalformedInput",
]


class PRRouting(unittest.TestCase):
    def test_reviewed_sources_never_drop_existing_offline_coverage(self):
        for domain, files in route.SOURCES.items():
            for stem in files:
                path = f"ios/MilesWrite/{domain}/{stem}.swift"
                with self.subTest(path=path):
                    self.assertTrue((CI.parents[1] / path).is_file())
                    groups = route.select([path, "ios/CHANGELOG.md"])
                    must_run = set(route.DOMAINS[domain])
                    must_run.update(s for s, _ in route.WITNESSES.get(f"{domain}/{stem}", ()))
                    if "SearchTests" in must_run:
                        self.assertIsNone(groups)
                    else:
                        self.assertEqual({s.split("/")[-1] for s in groups}, must_run)
                        for group in groups:
                            name = group.split("/")[-1]
                            self.assertIn(f"class {name}: XCTestCase", (CI.parent / (group + ".swift")).read_text())

    def test_each_extra_edge_has_a_real_source_type_used_inside_an_xctest(self):
        for key, witnesses in route.WITNESSES.items():
            domain, stem = key.split("/")
            self.assertIn(stem, route.SOURCES[domain])
            source = (CI.parent / "MilesWrite" / (key + ".swift")).read_text()
            for suite, symbol in witnesses:
                with self.subTest(key=key, suite=suite, symbol=symbol):
                    self.assertRegex(source, rf"(?m)^.*?\b(?:class|enum|struct|actor|protocol) {symbol}\b")
                    target = route.UI if suite in route.UI_SUITES else route.UNIT
                    tests = (CI.parent / target / (suite + ".swift")).read_text()
                    bodies = re.findall(r"^    func test\w+\([^\n]*\{(.*?)^    \}", tests, re.M | re.S)
                    self.assertTrue(any(re.search(rf"\b{symbol}\b", body) for body in bodies))

    def test_domain_boundaries_unreviewed_files_and_live_ocr_fall_back(self):
        for changes in [
                [AI, "ios/MilesWrite/Ink/InkModel.swift"], [AI, "ios/MilesWriteUITests/HomeTests.swift"],
                ["ios/MilesWrite/Documents/FilePanel.swift"], ["ios/MilesWrite/Ink/GraphTutor.swift"],
                ["ios/MilesWrite/Canvas/CanvasPDFPages.swift"], ["ios/MilesWrite/Assistant/Future.swift"],
                ["ios/MilesWrite/Ink/MathGraph.swift"], ["ios/MilesWrite/Search/SearchIndex.swift"],
                ["ios/MilesWriteTests/SearchTests.swift"],
                ["ios/MilesWriteTests/DocsTests.swift", "ios/MilesWriteTests/CloudTests.swift"]]:
            with self.subTest(changes=changes):
                self.assertIsNone(route.select(changes))
        groups = route.select(["ios/MilesWrite/Ink/InkModel.swift", "ios/MilesWriteTests/DocsTests.swift"])
        self.assertIn("MilesWriteTests/DocsTests", groups)
        self.assertIn("MilesWriteTests/CloudTests", groups)
        self.assertEqual(groups, sorted(set(groups)))

    def test_fail_closed(self):
        for other in ["ios/ci/test.sh", ".github/workflows/ios.yml", "ios/NoteOCR/Package.swift",
                      "ios/MilesWrite/Canvas/CanvasController.swift", "ios/MilesWrite/Storage/BoardStore.swift",
                      "ios/MilesWriteTests/NovelTests.swift", "ios/MilesWrite/Assistant/bad\nname.swift",
                      "server/index.ts"]:
            self.assertIsNone(route.select([AI, other]))
        self.assertIsNone(route.select([]))
        self.assertIsNone(route.from_merge(CI, "", "x" * 40))

    def test_no_partial_or_misleading_evidence(self):
        group, method = "MilesWriteTests/BoardTests", "BoardTests/testPersistence"
        case = "Test Case '-[MilesWriteTests.BoardTests testPersistence]' passed (1 second)."
        for line in ["info: " + case, case.replace("passed", "skipped"), case.replace("testPersistence", "testOther")]:
            self.assertTrue(route.verify([line], [group], [method]))
        self.assertFalse(route.verify([case, case], [group], [method]))

    def test_exact_pr_tree_and_real_cli_with_stub_sdk(self):
        f = test_lanes.TestLanes()
        f.setUp()
        self.addCleanup(f.doCleanups)
        root = f.root
        (root / "git").unlink()  # Real merge diff, not the lanes fixture's git stub.
        for helper in ("pr_tests.py", "pr_impact.py"):
            shutil.copy2(CI / helper, root / "ios/ci")
        groups = route.select([AI])
        graph = "ios/MilesWrite/Ink/MathGraph.swift"
        paths = [AI, graph] + ["ios/" + s + ".swift" for s in groups]
        for path in paths:
            p = root / path
            p.parent.mkdir(exist_ok=True, parents=True)
            p.write_text("before\n")
        def git(*args):
            return subprocess.check_output(["git", "-C", root, *args], stderr=subprocess.STDOUT).decode().strip()
        git("init", "-q"); git("config", "user.email", "fixture@example.invalid")
        git("config", "user.name", "Fixture"); git("add", "."); git("commit", "-qm", "base")
        base = git("rev-parse", "HEAD")
        git("checkout", "-qb", "pr")
        (root / AI).write_text("changed\n")
        git("commit", "-qam", "change")
        head = git("rev-parse", "HEAD")
        git("checkout", "-q", "--detach", base)
        git("merge", "--no-ff", "-qm", "merged", head)
        self.assertEqual(route.from_merge(root, base, head), groups)
        self.assertIsNone(route.from_merge(root, head, base))
        # Test summaries can't hide a stale/missing selector.
        verdicts = [f"Test Case '-[MilesWriteTests.{m.replace('/', ' ')}]' passed (0.01 seconds)." for m in CORE]
        verdicts += [f"Test Case '-[{g.replace('/', '.')} testSpecialty]' passed (0.01 seconds)." for g in groups]
        f.stub("xcodebuild", 'printf "%s\\n" "$@" > "$TRACE"; cat "$TEST_LOG"')
        log = root / "fixture.log"; log.write_text("\n".join(verdicts))
        env = dict(PR_BASE_SHA=base, PR_HEAD_SHA=head, TEST_LOG=str(log), PASSES="123")
        run = f.lane("changed", **env)
        self.assertEqual(run.returncode, 0, run.stdout)
        args = f.trace.read_text().splitlines()
        self.assertTrue(all("-only-testing:" + g in args for g in groups))
        self.assertIn("-skip-testing:MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse", args)
        log.write_text("\n".join(verdicts[1:]))
        self.assertNotEqual(f.lane("changed", **env).returncode, 0)
        run = f.lane("changed", **{**env, "PR_BASE_SHA": head})
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertNotIn("-only-testing", f.trace.read_text())
        # A graph-only edit reaches a whole search suite. Exercise the actual
        # CLI route to ensure no inclusion competes with the live exclusion.
        git("checkout", "-qb", "graph", base)
        (root / graph).write_text("graph changed\n")
        git("commit", "-qam", "graph")
        graph_head = git("rev-parse", "HEAD")
        git("checkout", "-q", "--detach", base)
        git("merge", "--no-ff", "-qm", "graph merge", graph_head)
        run = f.lane("changed", **{**env, "PR_HEAD_SHA": graph_head})
        self.assertEqual(run.returncode, 0, run.stdout)
        flags = [a for a in f.trace.read_text().splitlines() if a.startswith(("-only-testing", "-skip-testing"))]
        self.assertEqual(flags, ["-skip-testing:MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"])
        # A file rename has two sides, not just a trustworthy new name.
        git("checkout", "-q", "pr")
        git("mv", AI, AI.replace("TutorWeb", "Other"))
        git("commit", "-qm", "rename")
        head = git("rev-parse", "HEAD")
        git("checkout", "-q", "--detach", base)
        git("merge", "--no-ff", "-qm", "rename merge", head)
        self.assertIsNone(route.from_merge(root, base, head))


if __name__ == "__main__":
    unittest.main()

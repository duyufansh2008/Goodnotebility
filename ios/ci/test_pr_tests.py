"""Offline fixtures for exact-merge PR routing; no Apple SDK, compilation or simulator."""
from pathlib import Path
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
    def test_domain_union_real_tests_and_cross_module_consumers(self):
        for domain in route.DOMAINS:
            selectors = route.select([f"ios/MilesWrite/{domain}/Edited.swift", "ios/CHANGELOG.md"])
            self.assertTrue(selectors, domain)
            for group in selectors:
                suite = group.split("/")[-1]
                self.assertIn(f"class {suite}: XCTestCase", (CI.parent / (group + ".swift")).read_text())
        both = route.select([AI, "ios/MilesWrite/Ink/GraphTutor.swift", "ios/MilesWriteUITests/HomeTests.swift"])
        self.assertTrue({f"{route.UNIT}/NativeServicesTests", f"{route.UNIT}/PencilTests",
                         f"{route.UI}/HomeTests"} <= set(both))
        self.assertEqual(both, sorted(set(both)))
        self.assertIn(f"{route.UI}/SettingsNavigationTests", route.select(["ios/MilesWrite/Documents/FilePanel.swift"]))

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
        shutil.copy2(CI / "pr_tests.py", root / "ios/ci")
        groups = route.select([AI])
        paths = [AI] + ["ios/" + s + ".swift" for s in groups]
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

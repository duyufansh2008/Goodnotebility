"""Offline fixtures for exact-merge PR routing; no Apple SDK, compilation or simulator."""
from pathlib import Path
import json
import os
import plistlib
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import native_membership as membership
import pr_tests as route
from xctest_sources import suite_files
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


def fixture_project(paths):
    objects = {}

    def add(key, isa, **data):
        objects[key] = dict(isa=isa, **data)
        return key

    config = add("config", "XCBuildConfiguration", buildSettings={}, name="Debug")
    configs = add("config list", "XCConfigurationList", buildConfigurations=[config])
    targets = {}
    for target, dependencies in membership.DEPENDENCIES.items():
        deps = [add(f"dependency {target} {dep}", "PBXTargetDependency", target=dep)
                for dep in sorted(dependencies)]
        phase = add(f"sources {target}", "PBXSourcesBuildPhase", files=[])
        targets[target] = add(target, "PBXNativeTarget", name=target,
                              buildConfigurationList=configs, buildPhases=[phase], dependencies=deps)
    children = []
    for path in paths:
        file = add(path, "PBXFileReference", path=path.removeprefix("ios/"),
                   sourceTree="<group>")
        children.append(file)
        target = path.split("/")[1]
        build = add(f"build {path}", "PBXBuildFile", fileRef=file)
        objects[f"sources {target}"]["files"].append(build)
    for target in targets:
        if not objects[f"sources {target}"]["files"]:
            # A real target is not empty; give fixture-only targets explicit members.
            source = f"ios/{target}/Fixture.swift"
            file = add(source, "PBXFileReference", path=source.removeprefix("ios/"),
                       sourceTree="<group>")
            children.append(file)
            objects[f"sources {target}"]["files"].append(add("build " + source, "PBXBuildFile", fileRef=file))
    group = add("main group", "PBXGroup", children=children, sourceTree="<group>")
    root = add("project", "PBXProject", targets=list(targets), mainGroup=group,
               buildConfigurationList=configs)
    return dict(rootObject=root, objects=objects)


class PRRouting(unittest.TestCase):
    def test_directory_map_requires_real_suites_and_preserves_full_storage(self):
        plan = runpy.run_path(str(CI / "check-test-plans.py"))
        check = plan["check_domains"]
        parts = plan["partitions"]()
        check(CI.parent / "MilesWrite", parts)
        self.assertIsNone(route.select(["ios/MilesWrite/Storage/BoardStore.swift"]))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in set(route.DOMAINS) | {"Storage"}:
                (root / name).mkdir()
                (root / name / "Sample.swift").touch()
            check(root, parts)
            with self.assertRaisesRegex(SystemExit, "needs mapped suites"):
                check(root, {"empty": {"expected": []}})
            (root / "Unreviewed").mkdir()
            (root / "Unreviewed" / "Example.swift").touch()
            with self.assertRaisesRegex(SystemExit, "Unmapped Swift directories.*Unreviewed"):
                check(root, parts)

    def test_review_counts_track_moves_and_lost_assertions_separately(self):
        counts = runpy.run_path(str(CI / "check-test-plans.py"))["review_counts"]
        text = "    func testFirst() { XCTAssertTrue(ok); XCTFail() }\n// XCTAssertTrue(old)\n"
        old = counts([("MilesWriteTests/ExampleTests.swift", text)])
        moved = counts([("MilesWriteTests/ExampleTests/Topic.swift", text)])
        self.assertEqual(old, ({"MilesWriteTests/ExampleTests/testFirst"}, 2))
        self.assertEqual(old, moved)
        self.assertEqual(counts([("MilesWriteTests/ExampleTests.swift", text.replace("XCTFail()", "XCTSkip()"))]),
                         (old[0], 1))
        self.assertEqual(counts([]), (set(), 0))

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
                    tests = "\n".join(path.read_text() for path in suite_files(CI.parent / target, suite))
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

    def test_moved_sources_keep_dependencies_and_integrity_boundaries(self):
        for path in ("App/DeskLifecycle", "App/DeskSystemActions", "App/EditorScenes", "App/WritingDesk",
                     "App/StudyIntents", "Canvas/CanvasReader", "Canvas/CanvasSaving", "Canvas/CanvasInkInput",
                     "Canvas/DeskNavigation", "Storage/Library", "Storage/PagedOpening", "Storage/BoardArchive",
                     "Documents/ReaderMarkupSave", "Documents/DeskSharing", "Documents/DeskPDFExport",
                     "Assistant/TutorHistory", "Assistant/TutorAttachments", "Sync/DriveSyncScope",
                     "Sync/CloudTransport", "Sync/CloudLogin", "Settings/SystemPreferences"):
            source = f"ios/MilesWrite/{path}.swift"
            with self.subTest(path=path):
                self.assertTrue((CI.parents[1] / source).is_file())
                self.assertIsNone(route.select([source]))
        layout = "ios/MilesWrite/Canvas/DeskLayout.swift"
        selectors = route.select([layout, "ios/MilesWriteTests/SettingsTests/WindowAndToolbar.swift"])
        self.assertTrue({f"{route.UI}/{s}" for s in route.UI_SUITES} <= set(selectors))
        self.assertIn("MilesWriteTests/SettingsTests", selectors)
        self.assertIsNone(route.select([layout, AI]))
        for name in ("AssistantSessionTests", "CloudSessionTests", "StorageTransactionTests",
                     "LocalizationTests", "DeskLifetimeTests"):
            source = f"ios/MilesWriteTests/{name}.swift"
            self.assertTrue((CI.parents[1] / source).is_file())
            self.assertEqual(route.select([source]), [f"MilesWriteTests/{name}"])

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

    def test_shared_ui_helpers_and_journal(self):
        ui = sorted("MilesWriteUITests/" + name for name in route.UI_SUITES)
        home, settings, writing = [f"ios/{route.UI}/{suite}.swift" for suite in
                                   ("HomeTests", "SettingsNavigationTests", "WritingTests")]
        reveal = f"{route.UI}/TutorRevealDraftTests"
        self.assertEqual(route.select([f"ios/{reveal}.swift"]), [reveal])
        for product in ("App/HomeView", "Ink/InkModel", "Canvas/DeskToolbar", "Assistant/AssistantPanel"):
            self.assertIn(reveal, route.select([f"ios/MilesWrite/{product}.swift"]))
        self.assertEqual(route.select([home]), ui)
        self.assertEqual(route.select([settings, writing]), ui)
        self.assertEqual(route.select([writing]), ["MilesWriteUITests/WritingTests"])
        self.assertIsNone(route.select([settings, "ios/MilesWriteTests/BoardTests.swift"]))
        journal = "ios/MilesWrite/Journal/JournalView.swift"
        self.assertIn("MilesWriteUITests/SettingsNavigationTests", route.select([journal]))
        self.assertIn("MilesWriteTests/JournalTests", route.select([journal]))
        self.assertIsNone(route.select([journal, AI]))

    def test_xcode_membership_is_not_a_directory_name(self):
        paths = [AI, "ios/MilesWriteUITests/WritingTests.swift"]
        project = fixture_project(paths)
        self.assertEqual(membership.source_owners(project)[AI], {"MilesWrite"})
        objects = project["objects"]
        objects["sources StudyWidget"]["files"].append(f"build {AI}")
        self.assertEqual(membership.source_owners(project)[AI], {"MilesWrite", "StudyWidget"})
        objects["sources MilesWrite"]["files"].clear()
        with self.assertRaises(ValueError):
            membership.source_owners(project)

    def test_unreviewed_project_shapes_are_not_interpreted(self):
        for mutate in (
            lambda o: o["config"]["buildSettings"].update({"EXCLUDED_SOURCE_FILE_NAMES[sdk=iphoneos*]": "*"}),
            lambda o: o["config"].update(baseConfigurationReference="Generated.xcconfig"),
            lambda o: o["MilesWrite"].update(fileSystemSynchronizedGroups=["auto"]),
            lambda o: o["MilesWrite"].update(dependencies=[]),
            lambda o: o["main group"]["children"].append("main group"),
            lambda o: o[f"build {AI}"].update(platformFilter="ios"),
            lambda o: o[AI].update(path="../TutorWeb.swift"),
        ):
            with self.subTest(mutation=mutate):
                project = fixture_project([AI])
                mutate(project["objects"])
                with self.assertRaises(ValueError):
                    membership.source_owners(project)

    # git ls-tree resolves the project and source pathspecs relative to -C.
    # Match the actual PR selector even when invoked from inside ios/ci.
    repository = CI.parents[1]
    targets = {
        AI: "MilesWrite",
        "ios/MilesWriteTests/AssistantTests.swift": "MilesWriteTests",
        "ios/MilesWriteUITests/WritingTests.swift": "MilesWriteUITests",
        "ios/StudyWidget/StudyWidget.swift": "StudyWidget",
    }

    def test_committed_membership_paths_resolve_from_repository_root(self):
        paths = {membership.PROJECT, *self.targets}
        entries = route.git(self.repository, "ls-tree", "--name-only", "-z", "HEAD", "--", *sorted(paths))
        self.assertEqual(set(entries.decode().split("\0")[:-1]), paths)

    @unittest.skipUnless(sys.platform == "darwin", "Apple property-list converter not available")
    def test_apple_parser_on_actual_committed_project(self):
        # plutil and Git only; no Xcode project loading or Apple SDK.
        revision = route.git(self.repository, "rev-parse", "HEAD").decode().strip()
        self.assertTrue(membership.owns(self.repository, route.git, revision, self.targets))

    def test_exact_pr_tree_and_real_cli_with_stub_sdk(self):
        f = test_lanes.TestLanes()
        f.setUp()
        self.addCleanup(f.doCleanups)
        root = f.root
        (root / "git").unlink()  # Real merge diff, not the lanes fixture's git stub.
        for helper in ("pr_tests.py", "pr_impact.py", "native_membership.py", "xctest_sources.py"):
            shutil.copy2(CI / helper, root / "ios/ci")
        groups = route.select([AI])
        graph = "ios/MilesWrite/Ink/MathGraph.swift"
        paths = [AI, graph] + ["ios/" + s + ".swift" for s in groups]
        for path in paths:
            p = root / path
            p.parent.mkdir(exist_ok=True, parents=True)
            p.write_text("before\n")
        project = root / membership.PROJECT
        project.parent.mkdir(parents=True)
        fixture = fixture_project(paths)
        project.write_bytes(plistlib.dumps(fixture))
        f.stub("plutil", """[ "$*" = '-convert xml1 -o - -' ] || exit 9; cat""")
        def git(*args):
            return subprocess.check_output(["git", "-C", root, *args], stderr=subprocess.STDOUT).decode().strip()
        git("init", "-q"); git("config", "user.email", "fixture@example.invalid")
        git("config", "user.name", "Fixture"); git("add", "ios"); git("commit", "-qm", "base")
        base = git("rev-parse", "HEAD")
        git("checkout", "-qb", "pr")
        (root / AI).write_text("changed\n")
        git("commit", "-qam", "change")
        head = git("rev-parse", "HEAD")
        git("checkout", "-q", "--detach", base)
        git("merge", "--no-ff", "-qm", "merged", head)
        with patch.dict(os.environ, PATH=f.env["PATH"]):
            self.assertEqual(route.from_merge(root, base, head), groups)
            self.assertIsNone(route.from_merge(root, head, base))
            # Inspect immutable Git specs, not an uncommitted project rewrite.
            project.write_text("broken working copy")
            self.assertEqual(route.from_merge(root, base, head), groups)
            project.write_bytes(plistlib.dumps(fixture))
        # Test summaries can't hide a stale/missing selector.
        verdicts = [f"Test Case '-[MilesWriteTests.{m.replace('/', ' ')}]' passed (0.01 seconds)." for m in CORE]
        verdicts += [f"Test Case '-[{g.replace('/', '.')} testSpecialty]' passed (0.01 seconds)." for g in groups]
        f.stub("xcodebuild", 'printf "%s\\n" "$@" > "$TRACE"; cat "$TEST_LOG"')
        log = root / "fixture.log"; log.write_text("\n".join(verdicts))
        methods = ["MilesWriteTests/" + m for m in CORE] + [g + "/testSpecialty" for g in groups]
        env = dict(PR_BASE_SHA=base, PR_HEAD_SHA=head, TEST_LOG=str(log), PASSES=str(len(verdicts)),
                   FIXTURE_METHODS=json.dumps(methods))
        run = f.lane("changed", **env)
        self.assertEqual(run.returncode, 0, run.stdout)
        args = f.trace.read_text().splitlines()
        self.assertTrue(all("-only-testing:" + g in args for g in groups))
        self.assertIn("-skip-testing:MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse", args)
        log.write_text("\n".join(verdicts[1:]))
        self.assertNotEqual(f.lane("changed", **env).returncode, 0)
        log.write_text("\n".join(verdicts))
        run = f.lane("changed", **{**env, "PR_BASE_SHA": head})
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertNotIn("-only-testing", f.trace.read_text())
        # Conversion can fail by exit status or by malformed successful output.
        # Either way the full lane retains evidence checks from both targets.
        for converter in ("exit 7", "printf '%s' '<?xml version=\"1.0\"?><plist><dict>'"):
            with self.subTest(converter=converter):
                f.stub("plutil", converter)
                run = f.lane("changed", **env)
                self.assertEqual(run.returncode, 0, run.stdout)
                self.assertIn("PR test selection:\nfull", run.stdout)
                self.assertNotIn("-only-testing:", f.trace.read_text())
                failed = f.lane("changed", **{**env, "PASSES": "0"})
                self.assertNotEqual(failed.returncode, 0)
                self.assertIn("PR test selection:\nfull", failed.stdout)
        f.stub("plutil", "cat")
        # Source still exists with the exact eligible name, but is no longer a
        # member of its expected target at the merge revision.
        git("checkout", "-qb", "unowned-base", base)
        phase = fixture["objects"]["sources MilesWrite"]["files"]
        phase.remove("build " + AI)
        project.write_bytes(plistlib.dumps(fixture))
        git("commit", "-qam", "source membership changed before PR")
        unowned = git("rev-parse", "HEAD")
        git("checkout", "-qb", "unowned-pr")
        (root / AI).write_text("unowned change\n")
        git("commit", "-qam", "source text only")
        unowned_pr = git("rev-parse", "HEAD")
        git("checkout", "-q", "--detach", unowned)
        git("merge", "--no-ff", "-qm", "unowned merge", unowned_pr)
        run = f.lane("changed", **{**env, "PR_BASE_SHA": unowned, "PR_HEAD_SHA": unowned_pr})
        self.assertEqual(run.returncode, 0, run.stdout)
        self.assertIn("PR test selection:\nfull", run.stdout)
        self.assertNotIn("-only-testing:", f.trace.read_text())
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

"""Exercise both sides of the PR decision on disposable, real two-parent merges."""
import ast
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import pr_scope as route


class Scope(unittest.TestCase):
    def test_maintenance_examples_on_pr_and_push(self):
        examples = [
            # Failure diagnostics (#444, #448), UI dispatch (#426), PR description checks,
            # and unsigned manifest plus workflow (#532 before the split).
            ["ios/ci/failure_summary.py", "ios/ci/test.sh", "ios/ci/test_lanes.py"],
            ["ios/ci/failure_summary.py", "ios/ci/parallel_gate.py"],
            ["ios/ci/ui_split.py", "ios/ci/native_slot.py", ".github/workflows/ios.yml"],
            ["tools/ci/check_pr.py", "tools/ci/test_check_pr.py", ".github/workflows/pr-description.yml"],
            ["tools/ci/unsigned_manifest.py", "tools/ci/test_unsigned_manifest.py", ".github/workflows/ios.yml"],
            ["ios/ci/test_main_simulator.py", "ios/ci/main_simulator.py"],
            ["ios/ci/inktext/README.md"], ["ios/ci/inktext/train.py"], ["ios/ci/live-voice-assets.json"],
            ["ios/ci/preview_lookahead.py", "ios/ci/module_provenance.py", "ios/ci/mac_slots.py"],
        ]
        for paths in examples:
            diff = [("M", p) for p in [*paths, "docs/macos-runner.md", "ios/CHANGELOG.md"]]
            for push in (False, True):
                with self.subTest(paths=paths, push=push):
                    self.assertEqual(route.checked_scope(diff, "", "", main_push=push), ({"ci"}, False))

    def test_registered_scripts_parse_without_loading_models_or_executing_them(self):
        for path in sorted(route.MAINTENANCE):
            with self.subTest(path=path):
                source = route.ROOT / path
                self.assertTrue(source.is_file())
                if source.suffix == ".py":
                    ast.parse(source.read_bytes(), filename=path)
                if source.suffix == ".json":
                    json.loads(source.read_bytes())
        for line in (route.ROOT / "ios/ci/inktext/tegaki.tsv").read_text().splitlines():
            self.assertRegex(line, r"^[0-9a-f]{40}\t\S+\.xml$")

    def test_native_guides_mixed_with_diagnostics_require_verified_exclusion(self):
        # #528 has both engineering changes and a guide inside a synchronized target.
        guide = ("M", "ios/MilesWriteUITests/AGENTS.md")
        diff = [guide, ("M", ".github/workflows/ios-recheck.yml"), ("M", "ios/ci/recheck.py"),
                ("M", "ios/ci/test_recheck.py"), ("M", "ios/ci/failure_summary.py")]
        head = route.git("rev-parse", "HEAD").decode().strip()
        for push in (False, True):
            if os.uname().sysname == "Darwin":
                self.assertEqual(route.checked_scope(diff, "", head, main_push=push), ({"ci"}, True))
            with patch.object(route, "excluded_guides", return_value=False):
                self.assertEqual(route.checked_scope(diff, "", head, main_push=push), (route.ALL, False))
            for path in ["ios/MilesWriteUITests/HomeTests.swift", "ios/MilesWrite/Canvas/README.md",
                         "ios/MilesWrite.xcodeproj/project.pbxproj"]:
                self.assertIn("simulator", route.checked_scope(diff + [("M", path)], "", head, main_push=push)[0])

    def test_lookup_changes_cannot_relax_inventory_or_promotion(self):
        source = (route.ROOT / route.RECEIPT).read_bytes()
        diff = [("M", route.RECEIPT), ("M", "ios/ci/test_offline_batch.py")]
        edits = [(b"candidate", True), (b"fetch", True), (b"verify_empty_wakes", True),
                 (b"validate", False), (b"promotion", False), (b"record", False), (b"inventory", False)]
        for name, lookup in edits:
            start = source.index(b"\n", source.index(b"def " + name + b"("))
            edited = source[:start] + b"\n    pass" + source[start:]
            for push in (False, True):
                with self.subTest(name=name, push=push), patch.object(route, "git", side_effect=[source, edited]):
                    lanes, proof = route.checked_scope(diff, "a"*40, "b"*40, main_push=push)
                    self.assertEqual((lanes, proof), ({"ci"}, True) if lookup else (route.ALL, False))
        for edit in (b"invalid python!", source + b"\nOUTSIDE = True", source.replace(b"def fetch()", b"def fetch(x)")):
            with patch.object(route, "git", side_effect=[source, edit]):
                self.assertEqual(route.checked_scope(diff, "", ""), (route.ALL, False))
        with patch.object(route, "git", side_effect=OSError()):
            self.assertEqual(route.checked_scope(diff, "", ""), (route.ALL, False))

    def test_device_and_shared_validation_survive_without_simulator(self):
        for path in sorted(route.DEVICE_FILES | route.DEVICE_FIXTURES):
            for push in (False, True):
                with self.subTest(path=path, push=push):
                    diff = [("M", path), ("M", "ios/ci/test_device_workspace.py"), ("M", ".github/workflows/ios.yml")]
                    lanes, proof = route.checked_scope(diff, "", "", main_push=push)
                    self.assertEqual(lanes & route.NATIVE, {"device"})
                    self.assertIn("ci", lanes)
                    self.assertFalse(proof)
        for path in [*route.STATIC_IOS, "ios/MilesWrite/Assets.xcassets/AppIcon.appiconset/AppIcon.png"]:
            for push in (False, True):
                lanes, _ = route.checked_scope([("M", path), ("M", "ios/ci/recheck.py")], "", "", main_push=push)
                self.assertIn("shared", lanes)
                self.assertNotIn("simulator", lanes)
                self.assertEqual("device" in lanes, "Assets.xcassets" in path)
        for path, web in [("src/app.ts", route.BROWSER), ("server/data.ts", route.SERVER),
                          ("shared/example.json", route.WEB_CHECKS)]:
            diff = [("M", "ios/ci/package.sh"), ("M", "ios/ci/recheck.py"), ("M", path)]
            self.assertEqual(route.checked_scope(diff, "", "")[0], {"ci", "device"} | web)

    def test_mixed_product_proof_or_unidentified_input_cannot_hide_behind_ci(self):
        scripts = [("M", "ios/ci/failure_summary.py"), ("M", ".github/workflows/ios.yml")]
        for path in ["ios/MilesWrite/Storage/Board.swift", "ios/MilesWrite/Settings.xcstrings",
                     "ios/StudyWidget/StudyWidget.swift", "ios/NoteOCR/Package.swift", "ios/ci/smoke-tests.txt",
                     "ios/MilesWriteTests/BoardTests.swift", "ios/MilesWriteUITests/HomeTests.swift",
                     "ios/TestPlans/CoreTests.xctestplan", "ios/ci/full-test-evidence.py", "ios/ci/main-test-proof.sh",
                     "ios/ci/test_shards.py", "ios/ci/unregistered.py", "tools/ci/unknown.py",
                     "shared/tutor-prompts.json", *route.TEST_TARGET_FILES]:
            for push in (False, True):
                with self.subTest(path=path, push=push):
                    lanes, proof = route.checked_scope(scripts + [("M", path)], "", "", main_push=push)
                    self.assertIn("simulator", lanes)
                    self.assertFalse(proof)
        for status in ("D", "R", "T"):
            self.assertIsNone(route.non_simulator_scope(scripts + [(status, "ios/ci/mac_slots.py")]))

    def test_docs_cannot_hide_resources_or_product_changes(self):
        head = route.git("rev-parse", "HEAD").decode().strip()
        guide = ("M", "ios/MilesWrite/Canvas/AGENTS.md")
        for other in [("M", "ios/MilesWrite/Canvas/DeskActions.swift"),
                      ("A", "ios/MilesWrite/Canvas/README.md"), ("A", "ios/StudyWidget/AGENTS.md"),
                      ("M", "docs/not-markdown.json"), ("A", "tools/ci/test_shards.py"),
                      ("T", guide[1]), ("M", "ios/ci/package.sh")]:
            self.assertFalse(route.excluded_guides([guide, other], head))
        self.assertFalse(route.excluded_guides([("A", "ios/MilesWrite/Other/AGENTS.md")], head))
        self.assertFalse(route.excluded_guides([guide], "HEAD"))
        with patch.object(route, "git", return_value=b""):
            self.assertFalse(route.excluded_guides([guide], head))

    def test_excluded_guide_may_link_its_index(self):
        import sys
        with patch.dict(sys.modules, {"native_membership": unittest.mock.Mock()}):
            owns = sys.modules["native_membership"].owns
            owns.return_value = True
            guide = "ios/MilesWrite/Canvas/AGENTS.md"
            combined = [("M", guide), ("M", "docs/module-boundaries.md"),
                        ("M", "tools/ci/test_module_docs.py")]
            self.assertTrue(route.excluded_guides(combined, "a" * 40))
            self.assertEqual(owns.call_args.kwargs["guides"], [guide])
            owns.return_value = False
            self.assertFalse(route.excluded_guides(combined, "a" * 40))

    def test_lane_union(self):
        for path, expected in [
            ("ios/README.md", set()), ("docs/plan.md", set()),
            ("ios/ci/test_signing.py", {"ci"}), ("ios/ci/package.sh", {"ci", "device"}),
            ("ios/MilesWriteTests/InkModelTests.swift", {"shared", "simulator"}),
            ("ios/MilesWriteTests/DocsTests.swift", {"simulator"}),
            ("ios/MilesWriteUITests/HomeTests.swift", {"simulator"}),
            ("ios/MilesWrite/Assets.xcassets/icon.png", {"shared", "device"}),
            ("ios/MilesWrite/Storage/BoardStore.swift", route.NATIVE),
            ("ios/MilesWrite.xcodeproj/project.pbxproj", route.NATIVE | {"ci"}),
            ("ios/MilesWrite.xcodeproj/xcshareddata/xcschemes/MilesWrite.xcscheme", route.NATIVE | {"ci"}),
            ("ios/TestPlans/CoreTests.xctestplan", {"simulator"}),
            ("ios/NoteOCR/Package.swift", route.NATIVE),
            ("src/components/Icon.svelte", route.BROWSER),
            ("server/access.mjs", route.SERVER), ("tests/server/access.mjs", route.SERVER),
            ("shared/tutor-prompts.json", route.NATIVE | route.WEB_CHECKS),
            ("src/ink/ink.ts", route.WEB_CHECKS), ("tools/ci/pr_scope.py", route.ALL),
        ]:
            with self.subTest(path=path):
                self.assertEqual(route.scope([("M", path), ("A", "docs/more.md")]), expected)
        self.assertEqual(route.scope([("D", "server/old.mjs"), ("A", "src/new.ts")]), route.WEB_CHECKS)
        self.assertEqual(route.scope([("M", "ios/MilesWrite/bad\nname.swift")]), route.ALL)
        for diff in [None, [], [("T", "docs/test.md")]]:
            self.assertEqual(route.scope(diff), route.ALL)

    def test_skip_duplicate_device_build_only_for_verified_swift(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def git(*args):
                return subprocess.check_output(["git", "-C", tmp, *args], text=True).strip()
            git("init", "-q")
            git("config", "user.email", "fixture@example.invalid")
            git("config", "user.name", "Fixture")
            src = "ios/MilesWrite/App/HomeCopy.swift"
            for name in [src, "ios/MilesWrite.xcodeproj/project.pbxproj",
                         "ios/MilesWriteTests/BoardTests.swift", "ios/MilesWriteTests/SettingsTests.swift",
                         "ios/MilesWriteUITests/HomeTests.swift", "ios/MilesWriteUITests/TutorRevealDraftTests.swift",
                         "tools/ci/pr_scope.py",
                         "ios/ci/pr_tests.py", "ios/ci/pr_impact.py", "ios/ci/native_membership.py",
                         "ios/ci/xctest_sources.py"]:
                dest = root / name
                dest.parent.mkdir(exist_ok=True, parents=True)
                shutil.copyfile(route.ROOT / name, dest)
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            git("checkout", "-qb", "feature")
            with (root / src).open("a") as stream:
                stream.write("\n// fixture\n")
            (root / "docs").mkdir()
            (root / "docs/note.md").write_text("notes")
            git("add", ".")
            git("commit", "-qm", "feature")
            head = git("rev-parse", "HEAD")
            git("checkout", "-q", "--detach", base)
            git("merge", "--no-ff", "-qm", "merge", head)
            sha = git("rev-parse", "HEAD")
            with patch.object(route, "ROOT", root):
                self.assertIsNone(route.changes(head, base, sha))
                self.assertIsNone(route.changes(base, head, base))
                self.assertEqual(route.changes(base, head, sha), [("A", "docs/note.md"), ("M", src)])
            def plan(expected_head):
                out = root / "outputs"
                out.unlink(missing_ok=True)
                env = dict(os.environ, GITHUB_EVENT_NAME="pull_request", PR_BASE_SHA=base, PR_HEAD_SHA=expected_head,
                           GITHUB_SHA=sha, GITHUB_OUTPUT=str(out), GITHUB_STEP_SUMMARY=str(root / "summary"))
                subprocess.run(["python3", "-B", "tools/ci/pr_scope.py", "native"], cwd=tmp, env=env, check=True)
                return dict(line.split("=") for line in out.read_text().splitlines())
            self.assertEqual(plan(base)["device"], "true")
            self.assertEqual(plan(head)["simulator"], "true")
            if os.uname().sysname == "Darwin":
                self.assertEqual(plan(head)["device"], "false")

    def test_conditional_and_unidentified_sources_require_device(self):
        src = "ios/MilesWrite/Assistant/TutorDraft.swift"
        with patch.object(route, "git", side_effect=[b"old", b"#if DEBUG"]):
            self.assertFalse(route.narrow_sources([("M", src)], "a" * 40))
        self.assertFalse(route.narrow_sources([("A", src)], "a" * 40))
        self.assertFalse(route.narrow_sources([("M", "ios/Podfile")], "a" * 40))

    def test_only_explicit_ci_maintenance_can_use_the_fast_path(self):
        valid = [("M", "tools/ci/pr_scope.py"), ("M", ".github/workflows/ios.yml"),
                 ("A", ".github/workflows/ios-recheck.yml"), ("M", "ios/ci/test.sh"),
                 ("A", "ios/ci/recheck_pair.py"), ("M", "ios/ci/parallel_gate.py"),
                 ("M", "CHANGELOG.md"), ("A", "tools/ci/test_recheck_queue.py")]
        self.assertTrue(route.maintenance_only(valid))
        for diff in (None, [], [("M", "README.md")]):
            self.assertFalse(route.maintenance_only(diff))
        for extra in [("M", "ios/MilesWrite/App/HomeCopy.swift"), ("M", "ios/ci/package.sh"),
                      ("M", "ios/MilesWriteUITests/HomeTests.swift"), ("M", "ios/ci/test_shards.py"),
                      ("M", "ios/TestPlans/CoreTests.xctestplan"), ("M", "ios/ci/main-test-proof.sh"),
                      ("M", "src/main.ts"), ("M", "server/foo"), ("M", "tools/ci/unknown.py"),
                      ("M", "shared/tutor-prompts.json"), ("M", "docs/foo\n.md"),
                      ("D", "ios/ci/test.sh"), ("T", "tools/ci/pr_scope.py")]:
            with self.subTest(extra=extra):
                self.assertFalse(route.maintenance_only(valid + [extra]))

    def test_device_packaging_files_never_use_maintenance_fast_path(self):
        self.assertTrue(route.DEVICE_FILES.isdisjoint(route.MAINTENANCE))
        with patch.object(route, "MAINTENANCE", route.MAINTENANCE | route.DEVICE_FILES):
            for path in sorted(route.DEVICE_FILES):
                with self.subTest(path=path):
                    self.assertFalse(route.maintenance_only([("M", path)]))
                    lanes = route.scope([("M", path)])
                    self.assertEqual(lanes, {"ci", "device"})
                    self.assertNotIn("simulator", lanes)

    def test_project_and_default_scheme_retain_native_jobs_and_target_checks(self):
        for path in route.TEST_TARGET_FILES:
            with self.subTest(path=path), patch.object(route, "MAINTENANCE", route.MAINTENANCE | {path}):
                diff = [("M", path), ("M", "ios/ci/test_synchronized_targets.py")]
                self.assertFalse(route.maintenance_only(diff))
                self.assertEqual(route.scope(diff), route.NATIVE | {"ci"})

    def test_packaging_script_routes_only_device_and_ci_while_product_keeps_full_lanes(self):
        package = ("M", "ios/ci/package.sh")
        self.assertFalse(route.maintenance_only([package]))
        for other in [("M", "ios/ci/test.sh"), ("M", "tools/ci/pr_scope.py"),
                      ("M", "ios/MilesWrite/App/HomeCopy.swift"),
                      ("M", "ios/StudyWidget/StudyWidget.swift"),
                      ("M", "src/main.ts"), ("M", "server/access.mjs")]:
            with self.subTest(other=other):
                self.assertFalse(route.maintenance_only([package, other]))
        for path in ["ios/MilesWrite/App/HomeCopy.swift", "ios/MilesWrite/Storage/BoardStore.swift",
                     "ios/StudyWidget/StudyWidget.swift", "ios/MilesWriteTests/BoardTests.swift",
                     "ios/MilesWriteUITests/HomeTests.swift", "ios/TestPlans/CoreTests.xctestplan",
                     "src/main.ts", "server/access.mjs", "shared/tutor-prompts.json"]:
            with self.subTest(path=path):
                self.assertFalse(route.maintenance_only([("M", path)]))
                self.assertFalse(route.maintenance_only([("M", "tools/ci/pr_scope.py"), ("M", path)]))
        self.assertEqual(route.scope([package]), {"ci", "device"})
        self.assertEqual(route.scope([package, ("M", "ios/StudyWidget/StudyWidget.swift")]),
                         route.NATIVE | {"ci"})
        self.assertEqual(route.scope([package, ("M", "src/main.ts")]),
                         {"device", "ci", "web", "shared"})
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "out"
            summary = Path(tmp) / "summary"
            env = dict(GITHUB_EVENT_NAME="pull_request", GITHUB_REF="refs/pull/9/merge",
                       GITHUB_SHA="a" * 40, PR_BASE_SHA="b" * 40, PR_HEAD_SHA="c" * 40,
                       GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=str(summary))
            for diff, mode, expected in [
                ([package], "native", {"device"}),
                ([package], "web", {"ci"}),
                ([package, ("M", "ios/StudyWidget/StudyWidget.swift")], "native", {"simulator", "device"}),
                ([package, ("M", "src/main.ts")], "web", {"ci", "web", "shared"}),
            ]:
                with self.subTest(diff=diff, mode=mode):
                    output.unlink(missing_ok=True)
                    summary.unlink(missing_ok=True)
                    with patch.dict(os.environ, env), patch.object(route.sys, "argv", ["pr_scope.py", mode]), \
                            patch.object(route, "changes", return_value=diff):
                        route.main()
                    selected = {line.split("=")[0] for line in output.read_text().splitlines()
                                if line.endswith("=true")}
                    self.assertEqual(selected, expected)
                    self.assertNotIn("仅维护工程脚本", summary.read_text(encoding="utf-8"))

    def test_verified_push_uses_only_the_actual_first_parent(self):
        base, sha, head = "a" * 40, "b" * 40, "c" * 40
        for parents in ([base], [base, head], [head, base], [], [base, head, base]):
            with patch.object(route, "git", side_effect=[
                " ".join([sha] + parents).encode(), b"M\0ios/ci/test.sh\0"]):
                diff = route.changes(base, "", sha, push=True)
                self.assertEqual(route.maintenance_only(diff), parents in ([base], [base, head]))

    def test_fast_output_is_never_used_for_tags_manual_or_unknown_revisions(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "out"
            for event, ref, verified in [
                ("push", "refs/heads/main", True), ("pull_request", "refs/pull/2/merge", True),
                ("push", "refs/heads/main", False), ("push", "refs/tags/ios-v1", True),
                ("workflow_dispatch", "refs/heads/main", True), ("merge_group", "refs/heads/main", True),
            ]:
                env = dict(GITHUB_EVENT_NAME=event, GITHUB_REF=ref, GITHUB_SHA="a" * 40,
                           GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=str(Path(tmp) / "summary"))
                for mode in ("web", "native"):
                    output.unlink(missing_ok=True)
                    with patch.dict(os.environ, env), patch.object(route.sys, "argv", ["pr_scope.py", mode]), \
                         patch.object(route, "changes", return_value=[("M", "ios/ci/test.sh")] if verified else None):
                        route.main()
                    selected = {line.split("=")[0] for line in output.read_text().splitlines() if line.endswith("=true")}
                    fast = verified and (event == "pull_request" or (event == "push" and ref == "refs/heads/main"))
                    if mode == "native":
                        self.assertEqual(selected, set() if fast else route.NATIVE)
                    elif fast:
                        self.assertEqual(selected, {"ci"})
                    else:
                        self.assertTrue(route.WEB_CHECKS <= selected)

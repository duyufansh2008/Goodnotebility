"""Only synthetic PRs. Do not dispatch real builds for queue fixtures."""
from contextlib import chdir, redirect_stdout
import io
import json
import os
import subprocess
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

import auto_batch
import integration
import backlog
import batch_queue
import batch_rules


def item(n, path=None):
    return dict(pr=n, head=str(n)*40, time=1000, paths=[path or f"{n}.swift"], solo=False)


class AutomaticTests(unittest.TestCase):
    def test_dispatch_ready_queue_without_waiting_for_more_tickets(self):
        # Even tickets ahead of the runner clock must be eligible immediately.
        group = [dict(item(n), time=4102444800) for n in range(1, 7)]
        for size in range(len(group) + 1):
            with self.subTest(size=size):
                self.assertEqual(batch_queue.choose(reversed(group[:size])), group[:min(size, 4)])

    def test_oldest_first_skip_overlaps_and_duplicate_heads(self):
        oldest = dict(item(6), time=900)
        conflict = item(1, "6.swift")
        duplicate = dict(item(2), head=oldest["head"])
        self.assertEqual(batch_queue.choose([conflict, oldest]), [oldest])
        queue = [conflict, duplicate, item(3), item(4, "3.swift"), item(5), oldest]
        self.assertEqual(batch_queue.choose(queue), [oldest, item(3), item(5)])
        solo = dict(item(7), solo=True, time=1100)
        self.assertEqual(batch_queue.choose(queue + [solo]), [solo])

    def test_select_outputs_immediate_batch_then_rechecks_remaining_tickets(self):
        queue = {n: item(n) for n in range(1, 7)}
        with tempfile.TemporaryDirectory() as directory, patch.object(integration, "summary"), \
                patch.object(batch_queue, "snapshot", return_value={}), patch.object(integration, "previous"), \
                patch.object(batch_queue, "ready", return_value=queue), patch.object(auto_batch, "prepare"), \
                patch.object(auto_batch, "candidate", return_value=dict(plan_sha256="d"*64, prefix_trees=["c"*40])):
            integration.previous.return_value = None
            for expected in ([1, 2, 3, 4], [5, 6], []):
                output = Path(directory) / f"output-{len(expected)}"
                with patch.dict(os.environ, GITHUB_OUTPUT=str(output), RUNNER_TEMP=directory,
                                GITHUB_RUN_ID="99", GITHUB_RUN_ATTEMPT="1"):
                    integration.select("f"*40)
                outputs = dict(line.split("=", 1) for line in output.read_text().splitlines())
                if not expected:
                    self.assertNotIn("batch", outputs)
                    self.assertNotIn("plan", outputs)
                    continue
                self.assertEqual(json.loads(outputs["batch"]), [queue.pop(n) for n in expected])
                self.assertEqual(json.loads(outputs["plan"])["order"], expected)

    def test_only_ordinary_prs_enter_automatic_queue(self):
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

    def test_mixed_scopes_preserve_full_verification_without_queue_admission(self):
        pr = dict(draft=False, title="更新说明", base={"ref": "main"}, head={"ref": "feature/docs"}, labels=[])
        for sources in (["ios/MilesWrite/Sync/CloudDrive.swift"],
                        ["ios/MilesWriteUITests/HomeTests/ShelfRecovery.swift"],
                        ["ios/MilesWrite/Backup.xcstrings"],
                        [f"ios/MilesWrite/Canvas/Tool{n}.swift" for n in range(11)]):
            for other in ("docs/testing.md", "README.md", "tools/ci/batch_rules.py"):
                with self.subTest(sources=sources, other=other):
                    paths = sources + [other]
                    self.assertEqual(batch_rules.policy(paths), "direct")
                    diff = [("M", path) for path in paths]
                    for enabled in (True, False):
                        self.assertEqual(batch_rules.route(pr, diff, enabled), "full")
                    self.assertEqual(batch_rules.route(dict(pr, draft=True), diff, True), "draft")
        ordinary = [("M", "ios/MilesWrite/Canvas/DeskLayout.swift")]
        self.assertEqual(batch_rules.route(pr, ordinary + [("M", "docs/testing.md")], True), "direct")
        self.assertEqual(batch_rules.route(pr, ordinary, False), "direct")
        self.assertEqual(batch_rules.route(dict(pr, labels=[{"name": "ios-solo"}]), ordinary, False), "full")

    def test_validation_follows_persistence_and_permissions_after_moves(self):
        for stem in ("Canvas/CanvasSaving", "Canvas/CanvasReader", "App/EditorScenes", "App/DeskLifecycle",
                     "App/StudyAccess", "App/DeskSystemActions", "Settings/SystemPreferences",
                     "App/StudyIntents", "App/WritingDesk", "Canvas/DeskNavigation", "Documents/DeskSharing",
                     "Assistant/DeskQuestionPlayback", "Assistant/TutorAttachments", "Assistant/TutorHistory"):
            self.assertEqual(batch_rules.policy([f"ios/MilesWrite/{stem}.swift"]), "full")
        self.assertEqual(batch_rules.policy(["ios/MilesWrite/Canvas/DeskLayout.swift"]), "batch")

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
            with patch.object(batch_queue, "entry", return_value=dict(dict(item(1), ticket="old"), **changed)), \
                    patch.object(integration, "ticket", return_value={}), patch.object(subprocess, "run") as write:
                order = dict(id="a", run=1, members=[dict(item(1), ticket="old")], trees=["b"*40])
                self.assertFalse(integration.publish("f"*40, {1: dict(headRefOid=item(1)["head"])}, order,
                    dict(id="a", passed=[1], trees=["b"*40], tree="b"*40)))
                write.assert_not_called()

    def test_queue_and_backlog_pin_repository_instead_of_visibility(self):
        base = "a"*40
        repo = dict(databaseId=batch_queue.REPO_ID, nameWithOwner=batch_queue.REPO,
                    ref=dict(target=dict(oid=base)), pullRequests=dict(nodes=[], pageInfo=dict(hasNextPage=False)))
        for read, target in [(batch_queue.snapshot, "batch_queue.read_api"),
                             (backlog.live, "backlog.subprocess.check_output")]:
            for change in [dict(isPrivate=False), dict(isPrivate=True), dict(databaseId=None),
                           dict(databaseId=123), dict(nameWithOwner="another/Goodnotebility")]:
                data = json.dumps(dict(data=dict(repository=dict(repo, **change))))
                with self.subTest(read=read, change=change), patch(target, return_value=data):
                    if "isPrivate" in change:
                        self.assertEqual(read(base), {})
                    else:
                        with self.assertRaisesRegex(ValueError, "unexpected repository"):
                            read(base)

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
                  headRepository=dict(databaseId=batch_queue.REPO_ID, nameWithOwner=batch_queue.REPO),
                  headRefName="feature", title="修复",
                  author=dict(login=batch_queue.REPO.split("/")[0]), commits=dict(nodes=[dict(commit=commit)]),
                  labels=dict(nodes=[], pageInfo=dict(hasNextPage=False)),
                  files=dict(pageInfo=dict(hasNextPage=False), nodes=[
                      dict(path="ios/MilesWrite/Storage/BoardStore.swift", changeType="MODIFIED")]))
        record = backlog.eligible(pr, "a"*40, "f"*40)
        self.assertTrue(record["solo"])
        mixed = dict(pr["files"], nodes=pr["files"]["nodes"] + [
            dict(path="tools/ci/batch_rules.py", changeType="MODIFIED")])
        with self.assertRaisesRegex(ValueError, "范围涉及脚本"):
            backlog.eligible(dict(pr, files=mixed), "a"*40, "f"*40)
        for changed in [None, dict(pr, isDraft=True), dict(pr, headRepository=None),
                        dict(pr, headRepository=dict(pr["headRepository"], databaseId=123)),
                        dict(pr, headRefOid="c"*40), dict(pr, reviewDecision="CHANGES_REQUESTED")]:
            self.assertFalse(backlog.matches("f"*40, {1: changed}, [record]))
        commit["status"]["auto"] = dict(state="PENDING")
        self.assertFalse(backlog.matches("f"*40, {1: pr}, [record]))

    def test_device_attestation_observes_state_without_logging_paths_or_environment(self):
        sha, tree = "a"*40, "b"*40
        tool_cache = "/private/test-fixture/tool"
        device_cache = tool_cache + "/Goodnotebility/v1/review/Xcode-27C47/device"
        invalid_cache = tool_cache + "/another-root/Xcode-27C47/device"
        secret_path = b"synthetic-private-name"
        for cache, tool, files, expected_cache, tracked, untracked in [
            (device_cache, tool_cache, b"", "matches", 0, 0),
            (device_cache, tool_cache, (b" M " + secret_path + b"\n")*105, "matches", 100, 0),
            (invalid_cache, tool_cache, b"?? " + secret_path + b"\n", "outside_scope", 0, 1),
            (device_cache, None, b"?? dir/\n M " + secret_path + b"\n", "tool_cache_missing", 1, 1),
            (None, tool_cache, subprocess.CalledProcessError(128, ["git"]), "disabled", None, None),
        ]:
            with self.subTest(cache_scope=expected_cache, tracked=tracked, untracked=untracked):
                env = {key: value for key, value in {"RUNNER_TOOL_CACHE": tool,
                       "MILES_DEVICE_CACHE": cache, "FIXTURE_PRIVATE": "arbitrary-value"}.items() if value}
                output = io.StringIO()
                with patch.dict(os.environ, env, clear=True), redirect_stdout(output), \
                        patch.object(subprocess, "check_output", side_effect=[
                            sha.encode() + b"\n", b"c"*40 + b"\n", files]) as read:
                    auto_batch.device_attestation_observation("pre_device", sha, tree)
                line = output.getvalue()
                self.assertTrue(line.startswith("Batch device attestation: "))
                self.assertEqual(json.loads(line.split(": ", 1)[1]), {
                    "phase": "pre_device", "head_matches": True, "tree_matches": False,
                    "git_status_readable": files is not None and isinstance(files, bytes),
                    "cache_scope": expected_cache, "tracked_entries_capped_at_100": tracked,
                    "untracked_entries_capped_at_100": untracked,
                })
                for undisclosed in (tool_cache, secret_path.decode(), "arbitrary-value", sha):
                    self.assertNotIn(undisclosed, line)
                for call in read.call_args_list:
                    self.assertEqual(call.kwargs["env"]["GIT_OPTIONAL_LOCKS"], "0")
                    self.assertEqual(call.kwargs["timeout"], 3)
                    self.assertEqual(call.kwargs["stderr"], subprocess.DEVNULL)
        output = io.StringIO()
        with redirect_stdout(output), patch.object(subprocess, "check_output", side_effect=[
                subprocess.TimeoutExpired(["git"], 3), b"malformed", b""]) as read:
            auto_batch.device_attestation_observation("device_failed", sha, tree)
        data = json.loads(output.getvalue().split(": ", 1)[1])
        self.assertIsNone(data["head_matches"])
        self.assertIsNone(data["tree_matches"])
        self.assertTrue(data["git_status_readable"])
        self.assertEqual(read.call_count, 3)
        with patch("builtins.print", side_effect=OSError("diagnostic output unavailable")), \
                patch.object(subprocess, "check_output", side_effect=OSError("Git unavailable")):
            self.assertIsNone(auto_batch.device_attestation_observation("device_failed", sha, tree))

    def test_device_attestation_is_diagnostic_and_cannot_publish_failed_device(self):
        revision = (Path(__file__).resolve().parents[2] / "ios/ci/source-revision.sh").read_bytes()
        fixture_dir = Path("ios/build/Tests.fixture")
        lock = Path("ios/MilesWrite.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        metadata = Path("ios/NoteOCR/.swiftpm/xcode/package.xcworkspace/contents.xcworkspacedata")
        real_run = subprocess.run

        def git(*args):
            return subprocess.check_output(["git", *args], text=True).strip()

        def source_revision():
            return subprocess.check_output(["bash", "ci/source-revision.sh"], cwd="ios", text=True)

        for success in (False, True):
            with self.subTest(device_passed=success), tempfile.TemporaryDirectory() as directory, \
                    tempfile.TemporaryDirectory() as repo, chdir(repo):
                root = Path(directory)
                job_output = root / "job-output"
                stages = []
                git("init", "-q", "-b", "main")
                Path("ios/ci").mkdir(parents=True)
                Path("ios/ci/source-revision.sh").write_bytes(revision)
                Path("ios/.gitignore").write_text("build/\n")
                git("add", ".")
                git("-c", "user.name=Fixture", "-c", "user.email=fixture@invalid", "commit", "-qm", "base")
                sha, tree = git("rev-parse", "HEAD"), git("rev-parse", "HEAD^{tree}")
                plan = {"combined_commit": sha, "combined_tree": tree}
                fixture_dir.mkdir(parents=True)
                (fixture_dir / "full-test-evidence.json").write_text(json.dumps({
                    "commit": sha, "xcresult": {"result": "Passed", "failedTests": 0},
                }))

                def run(args, **kwargs):
                    if args[0] == "git" or args[:2] == ["bash", "ci/source-revision.sh"]:
                        return real_run(args, **kwargs)
                    if args == ["python3", "-B", "ios/ci/catalogs.py"]:
                        stages.append("catalogs")
                        self.assertTrue(kwargs["check"])
                        self.assertEqual(kwargs["env"]["PR_BASE_SHA"], "c"*40)
                        self.assertEqual(git("rev-parse", "HEAD"), sha)
                    if args[0] == "ios/ci/test.sh":
                        stages.append("xctest")
                        self.assertEqual(source_revision(), sha)
                        for path in (lock, metadata):
                            path.parent.mkdir(parents=True)
                            path.write_text("fixture")
                        self.assertEqual(source_revision(), "")
                        Path(kwargs["env"]["GITHUB_OUTPUT"]).write_text(f"dir={fixture_dir}\n")
                    if args[0] == "ios/ci/package.sh":
                        stages.append("verify")
                        self.assertEqual(args, ["ios/ci/package.sh", "verify"])
                        self.assertTrue(kwargs["check"])
                        self.assertNotEqual(Path.cwd(), Path(repo).resolve())
                        self.assertEqual(source_revision(), sha)
                        self.assertFalse(lock.exists() or metadata.exists())
                        if not success:
                            raise subprocess.CalledProcessError(1, args)
                    return subprocess.CompletedProcess(args, 0)

                def observe(phase, actual_sha, actual_tree):
                    self.assertEqual((actual_sha, actual_tree), (sha, tree))
                    stages.append(phase)

                with patch.dict(os.environ, RUNNER_TEMP=directory, GITHUB_OUTPUT=str(job_output)), \
                        patch.object(auto_batch, "candidate", return_value=plan), \
                        patch.object(auto_batch, "summary"), \
                        patch.object(auto_batch, "device_attestation_observation", side_effect=observe), \
                        patch.object(subprocess, "run", side_effect=run):
                    if success:
                        auto_batch.run("c"*40, [item(1), item(2)])
                    else:
                        with self.assertRaises(subprocess.CalledProcessError) as error:
                            auto_batch.run("c"*40, [item(1), item(2)])
                        self.assertEqual(error.exception.returncode, 1)
                self.assertEqual(stages, ["catalogs", "pre_xctest", "xctest", "post_xctest", "pre_device", "verify"]
                                 + ([] if success else ["device_failed"]))
                self.assertEqual(lock.read_text(), "fixture")
                self.assertEqual(metadata.read_text(), "fixture")
                self.assertEqual(len(git("worktree", "list").splitlines()), 1)
                self.assertFalse(list(root.glob("batch-device-*")))
                receipt = root / "batch-evidence" / (sha + ".json")
                self.assertEqual(receipt.exists(), success)
                self.assertEqual(job_output.exists(), success)
                if success:
                    self.assertTrue(json.loads(receipt.read_text())["device_verified"])
                with self.assertRaisesRegex(ValueError, "commit or tree"):
                    auto_batch.check_candidate(sha, "0"*40, simulator=True)
                with self.assertRaisesRegex(ValueError, "checkout changes"):
                    auto_batch.check_candidate(sha, tree)
                source = Path("ios/Unexpected.swift")
                source.touch()
                with self.assertRaisesRegex(ValueError, "checkout changes"):
                    auto_batch.check_candidate(sha, tree, simulator=True)
                source.unlink()
                git("add", str(lock))
                with self.assertRaisesRegex(ValueError, "checkout changes"):
                    auto_batch.check_candidate(sha, tree, simulator=True)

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
            sections = [f"## Section {n}\n" for n in range(1, 6)]
            notes.write_text("".join(sections))
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            selected = []
            for n in range(1, 5):
                git("switch", "-qc", f"feature{n}", base)
                src = root / f"ios/MilesWrite/App/Feature{n}.swift"
                src.parent.mkdir(parents=True, exist_ok=True)
                src.write_text(f"struct Feature{n} {{}}\n")
                notes.write_text("".join(line + (f"- {n}\n" if i == n else "")
                                         for i, line in enumerate(sections, 1)))
                git("add", ".")
                git("commit", "-qm", f"feature{n}")
                selected.append(dict(pr=n, head=git("rev-parse", "HEAD"), tree=git("rev-parse", "HEAD^{tree}"),
                                     merge="0"*40))
                git("switch", "-q", "main")
            for group in [[1], [1, 2, 3, 4]]:
                result = auto_batch.candidate(base, selected, group, directory)
                self.assertEqual(result["prefix_trees"][-1], result["combined_tree"])
                self.assertEqual(len(result["prefix_trees"]), len(group))
                self.assertEqual(result, auto_batch.candidate(base, selected, group, directory, materialize=False))
                contents = git("show", result["combined_commit"] + ":ios/CHANGELOG.md")
                self.assertEqual(set(contents.splitlines()), {s.strip() for s in sections} | {f"- {n}" for n in group})
                self.assertFalse(result["merge_authorized"])
                self.assertEqual(git("rev-parse", "HEAD"), base)

            # #328 and #330 both appended under the same bullet. The legacy
            # union would test a tree that cannot be squashed in this order.
            for m in selected:
                git("switch", "-qc", f"collision{m['pr']}", m["head"])
                notes.write_text("".join(sections) + f"- {m['pr']}\n")
                git("commit", "-qam", "same insertion point")
                m.update(head=git("rev-parse", "HEAD"), tree=git("rev-parse", "HEAD^{tree}"))
                git("switch", "-q", "main")
            for materialize in [True, False]:
                with self.assertRaisesRegex(auto_batch.MergeConflict, "#2: changelog_conflict"):
                    auto_batch.candidate(base, selected, [1, 2, 3, 4], directory, materialize=materialize)
                self.assertEqual(git("rev-parse", "HEAD"), base)
            notes.write_text("".join(sections) + "- main\n")
            git("commit", "-qam", "advance main")
            newer = git("rev-parse", "HEAD")
            members = [dict(pr=m["pr"], head=m["head"], solo=False,
                            paths=[f"ios/MilesWrite/App/Feature{m['pr']}.swift"]) for m in selected]
            preview = backlog.build(newer, members, checkout=directory)
            actual = backlog.build(newer, members, materialize=True, checkout=directory)
            self.assertEqual(preview, actual)
            contents = git("show", actual["combined_commit"] + ":ios/CHANGELOG.md")
            self.assertEqual(set(contents.splitlines()), {s.strip() for s in sections} |
                             {"- main", "- 1", "- 2", "- 3", "- 4"})
            self.assertEqual(git("rev-parse", "HEAD"), newer)
            source = root / "ios/MilesWrite/App/Feature1.swift"
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text("struct Different {}\n")
            git("add", ".")
            git("commit", "-qm", "conflicting source")
            with self.assertRaisesRegex(ValueError, "合并冲突"):
                backlog.build(git("rev-parse", "HEAD"), members, checkout=directory)

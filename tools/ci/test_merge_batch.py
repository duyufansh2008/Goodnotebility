"""Offline regression fixtures: actual Git trees, synthetic GitHub API responses."""
import copy
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import merge_batch as batch


REPO = "example/Notes"


class BatchTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@invalid")
        self.git("commit", "-q", "--allow-empty", "-m", "fixture base")
        self.base = self.git("rev-parse", "HEAD")
        self.prs = {1: self.pr(1, "drawing"), 2: self.pr(2, "shelf")}

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.path), *args], text=True).strip()

    def pr(self, n, path, *, mode="100644"):
        self.git("switch", "-q", "-c", f"feature-{n}", self.base)
        p = self.path / path
        p.parent.mkdir(parents=True, exist_ok=True)
        if mode == "120000":
            p.symlink_to("Target.swift")
        else:
            p.write_text(f"{n}\n")
            if mode == "100755":
                p.chmod(0o755)
        self.git("add", "--", path)
        self.git("commit", "-qm", f"feature {n}")
        head = self.git("rev-parse", "HEAD")
        tree = self.git("rev-parse", "HEAD^{tree}")
        preview = self.git("commit-tree", tree, "-p", self.base, "-p", head, "-m", "preview")
        self.git("switch", "-q", "main")
        return {"number": n, "state": "OPEN", "isDraft": False, "isCrossRepository": False,
                "headRepository": {"nameWithOwner": REPO}, "baseRefName": "main", "baseRefOid": self.base,
                "headRefOid": head, "author": {"login": "student"}, "mergeable": "MERGEABLE",
                "reviewDecision": "APPROVED", "potentialMergeCommit": {"oid": preview, "tree": {"oid": tree},
                    "parents": {"totalCount": 2, "nodes": [{"oid": self.base}, {"oid": head}]}},
                "latestOpinionatedReviews": {"pageInfo": {"hasNextPage": False}, "nodes": [
                    {"id": f"review-{n}", "state": "APPROVED", "author": {"__typename": "User", "login": "writer"},
                     "commit": {"oid": head}}]}}

    def read(self, repo, numbers):
        return self.base, [batch.member(repo, self.base, n, self.prs[n]) for n in numbers]

    def plan(self, *numbers):
        return batch.plan(REPO, numbers, self.path, self.read)

    def test_combination_order_digest_and_unchanged_source(self):
        before = self.git("show-ref")
        a = self.plan(1, 2)
        self.assertEqual(a, self.plan(1, 2))
        reverse = self.plan(2, 1)
        self.assertEqual(a["combined_tree"], reverse["combined_tree"])
        self.assertNotEqual(a["combined_commit"], reverse["combined_commit"])
        self.assertNotEqual(a["plan_sha256"], reverse["plan_sha256"])
        self.assertEqual(a["mode"], "dry-run")
        self.assertFalse(a["merge_authorized"] or a["tests_run"])
        self.assertEqual(before, self.git("show-ref"))
        self.assertEqual(self.git("status", "--porcelain"), "")
        with self.assertRaises(subprocess.CalledProcessError):
            subprocess.run(["git", "-C", str(self.path), "cat-file", "-e", a["combined_commit"]],
                           stderr=subprocess.DEVNULL, check=True)

    def test_materialized_native_batch_matches_dry_run_without_moving_refs(self):
        self.prs[3] = self.pr(3, "ios/MilesWrite/App/One.swift")
        self.prs[4] = self.pr(4, "ios/MilesWriteUITests/Two.swift")
        before = self.git("show-ref")
        expected = self.plan(3, 4)
        result = batch.plan(REPO, [3, 4], self.path, self.read, materialize=True)
        self.assertEqual(result, expected)
        self.assertEqual(self.git("rev-parse", result["combined_commit"] + "^{tree}"), expected["combined_tree"])
        self.assertEqual(before, self.git("show-ref"))
        with self.assertRaisesRegex(ValueError, "non-native"):
            batch.plan(REPO, [1, 3], self.path, self.read, materialize=True)

    def test_reviewed_candidate_preserves_nested_sources_notes_and_file_modes(self):
        unit = "ios/MilesWriteTests/PencilTests/PagedDrawing.swift"
        ui = "ios/MilesWriteUITests/WritingTests/Part_2.swift"
        note = "changes/ios/" + "a" * 32 + ".md"
        self.prs[3] = self.pr(3, unit)
        self.prs[4] = self.pr(4, ui)
        self.prs[5] = self.pr(5, note)
        with patch.dict("sys.modules", {"batch_rules": None}):
            preview = self.plan(3, 4, 5)
        result = batch.plan(REPO, [3, 4, 5], self.path, self.read, materialize=True)
        self.assertEqual(result, preview)
        paths = self.git("ls-tree", "-r", "--name-only", result["combined_tree"]).splitlines()
        self.assertEqual(paths, [note, unit, ui])

        self.git("config", "core.filemode", "true")
        for n, (path, mode, reason) in enumerate([
            ("ios/MilesWrite/Localizable.xcstrings", "100644", "non-native"),
            ("ios/MilesWrite/App/笔记.swift", "100644", "non-native"),
            ("ios/ci/Tool.swift", "100644", "non-native"),
            ("ios/MilesWrite/App/Executable.swift", "100755", "unexpected file type"),
            ("ios/MilesWrite/App/Link.swift", "120000", "unexpected file type"),
        ], start=6):
            with self.subTest(path=path, mode=mode):
                self.prs[n] = self.pr(n, path, mode=mode)
                self.assertEqual(self.git("ls-tree", self.prs[n]["headRefOid"], "--", path).split()[0], mode)
                with self.assertRaisesRegex(ValueError, reason):
                    batch.plan(REPO, [3, n], self.path, self.read, materialize=True)

    def test_overlapping_and_directory_file_conflicts(self):
        self.prs[3] = self.pr(3, "drawing")
        with self.assertRaisesRegex(ValueError, "overlap"):
            self.plan(1, 3)
        self.prs[4] = self.pr(4, "drawing/page")
        with self.assertRaises(subprocess.CalledProcessError):
            self.plan(1, 4)

    def test_nonconflicting_release_notes_are_not_a_source_collision(self):
        path = self.path / "CHANGELOG.md"
        original = [f"entry {i}\n" for i in range(20)]
        path.write_text("".join(original))
        self.git("add", "--", "CHANGELOG.md")
        self.git("commit", "-qm", "notes base")
        self.base = self.git("rev-parse", "HEAD")
        for n, line in [(3, 2), (4, 17)]:
            self.prs[n] = self.pr(n, f"area-{n}")
            self.git("switch", "-q", f"feature-{n}")
            entries = original[:]
            entries[line] = f"feature {n}\n"
            path.write_text("".join(entries))
            self.git("commit", "-qam", "release note")
            head = self.git("rev-parse", "HEAD")
            tree = self.git("rev-parse", "HEAD^{tree}")
            pr = self.prs[n]
            pr["headRefOid"] = pr["latestOpinionatedReviews"]["nodes"][0]["commit"]["oid"] = head
            pr["potentialMergeCommit"] = {"oid": self.git("commit-tree", tree, "-p", self.base,
                "-p", head, "-m", "preview"), "tree": {"oid": tree},
                "parents": {"totalCount": 2, "nodes": [{"oid": self.base}, {"oid": head}]}}
            self.git("switch", "-q", "main")
        self.assertEqual(len(self.plan(3, 4)["ordered_members"]), 2)

    def test_filtered_prepare_hydrates_exact_missing_notes_and_source_without_checkout(self):
        notes = self.path / "ios/CHANGELOG.md"
        notes.parent.mkdir()
        notes.write_text("## Pending\n")
        self.git("add", "ios/CHANGELOG.md")
        self.git("commit", "-qm", "release notes base")
        base = self.base = self.git("rev-parse", "HEAD")
        self.pr(3, "ios/MilesWrite/App/Fixture.swift")
        self.git("switch", "-q", "feature-3")
        notes.write_text("## Pending\n- one\n")
        (self.path / "ios/MilesWrite/Search.xcstrings").write_text("{}\n")
        self.git("add", "ios/CHANGELOG.md", "ios/MilesWrite/Search.xcstrings")
        self.git("commit", "-qm", "new notes and localization")
        head = self.git("rev-parse", "HEAD")
        tree = self.git("rev-parse", "HEAD^{tree}")
        blobs = [self.git("rev-parse", base + ":ios/CHANGELOG.md")]
        blobs += [self.git("rev-parse", head + ":" + name) for name in
                  ("ios/CHANGELOG.md", "ios/MilesWrite/App/Fixture.swift", "ios/MilesWrite/Search.xcstrings")]
        self.git("switch", "-q", "main")
        self.git("config", "uploadpack.allowFilter", "true")
        self.git("config", "uploadpack.allowReachableSHA1InWant", "true")
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1")
        with tempfile.TemporaryDirectory() as temp:
            fixture = Path(temp) / "filtered"
            batch.git(self.path, env, "clone", "--quiet", "--no-checkout", "--filter=blob:none",
                      "--depth=1", "--branch=main", self.path.as_uri(), str(fixture))
            batch.git(fixture, env, "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--unshallow",
                      "origin", "refs/heads/feature-3")
            # Remove even the toy origin: the reader below is an explicit local fixture.
            batch.git(fixture, env, "remote", "remove", "origin")
            before = batch.git(fixture, env, "show-ref")
            worktree = batch.git(fixture, env, "status", "--porcelain")
            def read(_repo, _numbers):
                return base, [dict(pr=3, head=head, individual_tree=tree)]
            with self.assertRaises(subprocess.CalledProcessError):
                batch.compose(REPO, [3], fixture, read, materialize=True, automatic=True)
            with self.assertRaisesRegex(ValueError, "hash does not match"):
                batch.hydrate_batch_blobs(REPO, base, [head], fixture, read_blob=lambda *_: b"wrong content")
            with self.assertRaisesRegex(ValueError, "oversized"):
                batch.hydrate_batch_blobs(REPO, base, [head], fixture,
                                         read_blob=lambda *_: b"x" * (batch.MAX_BATCH_BLOB_BYTES + 1))
            for sha in blobs:
                with self.assertRaises(subprocess.CalledProcessError):
                    batch.git(fixture, env, "cat-file", "-e", sha)
            fetched = []
            def read_blob(repo, sha, _timeout):
                self.assertEqual(repo, REPO)
                self.assertIn(sha, blobs)
                fetched.append(sha)
                return batch.git(self.path, env, "cat-file", "blob", sha)
            self.assertEqual(batch.hydrate_batch_blobs(REPO, base, [head], fixture, read_blob=read_blob), 4)
            self.assertCountEqual(fetched, blobs)
            self.assertEqual(batch.hydrate_batch_blobs(REPO, base, [head], fixture, read_blob=read_blob), 0)
            self.assertCountEqual(fetched, blobs)
            result = batch.compose(REPO, [3], fixture, read, materialize=True, automatic=True)
            self.assertEqual(result["combined_tree"], tree)
            self.assertFalse(result["tests_run"] or result["merge_authorized"])
            self.assertEqual(batch.git(fixture, env, "show-ref"), before)
            self.assertEqual(batch.git(fixture, env, "remote"), b"")
            self.assertEqual(batch.git(fixture, env, "status", "--porcelain"), worktree)

    def test_complete_checkout_does_not_fetch_and_wrong_base_fails_before_api(self):
        member = self.pr(3, "ios/MilesWrite/App/Fixture.swift")
        head = member["headRefOid"]
        before = self.git("show-ref")
        with patch.object(batch, "fetch_batch_blob") as read:
            self.assertEqual(batch.hydrate_batch_blobs(REPO, self.base, [head], self.path, read_blob=read), 0)
            with self.assertRaisesRegex(ValueError, "not pinned main"):
                batch.hydrate_batch_blobs(REPO, head, [head], self.path, read_blob=read)
            with self.assertRaisesRegex(ValueError, "unexpected blob hydration scope"):
                batch.hydrate_batch_blobs(REPO, self.base, [self.prs[1]["headRefOid"]], self.path, read_blob=read)
            read.assert_not_called()
        self.assertEqual(self.git("show-ref"), before)
        self.assertEqual(self.git("status", "--porcelain"), "")

    def test_remote_batch_blob_parser_refuses_malformed_length_or_identity(self):
        sha = "a" * 40
        for answer in [
            b"",
            json.dumps(dict(sha="c" * 40, size=1, content="eA==")).encode(),
            json.dumps(dict(sha=sha, size=batch.MAX_BATCH_BLOB_BYTES + 1, content="eA==")).encode(),
            json.dumps(dict(sha=sha, size=1, content="####")).encode(),
            json.dumps(dict(sha=sha, size=2, content="eA==")).encode(),
        ]:
            with self.subTest(payload=answer), patch.object(batch.subprocess, "check_output", return_value=answer) as call:
                with self.assertRaises(ValueError):
                    batch.fetch_batch_blob(REPO, sha, 2)
                self.assertEqual(call.call_args.args[0][:7],
                    ["gh", "api", "--hostname", "github.com", "--method", "GET", f"repos/{REPO}/git/blobs/{sha}"])
                self.assertEqual(call.call_args.kwargs["timeout"], 2)

    def test_refuses_invalid_members_and_stale_review(self):
        changes = [("isDraft", True), ("state", "CLOSED"), ("isCrossRepository", True),
                   ("headRepository", {"nameWithOwner": "fork/Notes"}), ("baseRefName", "other"),
                   ("baseRefOid", "0" * 40), ("reviewDecision", None), ("mergeable", "UNKNOWN"),
                   ("potentialMergeCommit", None)]
        for field, value in changes:
            with self.subTest(field=field), self.assertRaises(ValueError):
                batch.member(REPO, self.base, 1, dict(self.prs[1], **{field: value}))
        for field, value in [("state", "DISMISSED"), ("state", "CHANGES_REQUESTED"),
                             ("author", {"__typename": "Bot", "login": "bot"}),
                             ("author", {"__typename": "User", "login": "STUDENT"}),
                             ("commit", {"oid": self.base})]:
            pr = copy.deepcopy(self.prs[1])
            pr["latestOpinionatedReviews"]["nodes"][0][field] = value
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                batch.member(REPO, self.base, 1, pr)
        self.prs[1]["latestOpinionatedReviews"]["pageInfo"]["hasNextPage"] = True
        with self.assertRaises(ValueError):
            self.plan(1, 2)

    def test_identity_and_midplan_drift(self):
        for seq in [(1,), (1, 1), (1, 2, 3, 4, 5)]:
            with self.assertRaises(ValueError):
                self.plan(*seq)
        initial = self.read(REPO, [1, 2])
        changed = copy.deepcopy(initial)
        changed[1][1]["approvals"] = ["different-review"]
        reads = iter([initial, changed])
        with self.assertRaisesRegex(ValueError, "changed during"):
            batch.plan(REPO, [1, 2], self.path, lambda *_: next(reads))
        self.prs[1]["potentialMergeCommit"]["tree"]["oid"] = "1" * 40
        with self.assertRaisesRegex(ValueError, "differs"):
            self.plan(1, 2)
        self.prs[1]["potentialMergeCommit"]["parents"]["nodes"].reverse()
        with self.assertRaisesRegex(ValueError, "preview"):
            self.plan(1, 2)

    def test_live_reader_contract(self):
        data = {"nameWithOwner": REPO, "ref": {"target": {"oid": self.base}},
                "p1": self.prs[1], "p2": self.prs[2]}
        with patch.object(batch.subprocess, "check_output",
                          return_value=json.dumps({"data": {"repository": data}})) as run:
            self.assertEqual(batch.snapshot(REPO, [1, 2]), self.read(REPO, [1, 2]))
            args = run.call_args.args[0]
            self.assertEqual(args[:5], ["gh", "api", "--hostname", "github.com", "graphql"])
            self.assertIn("writersOnly:true", args[6])
            self.assertNotIn("mutation", args[6])


if __name__ == "__main__":
    unittest.main()

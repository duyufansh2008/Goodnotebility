import unittest

from recheck_queue import check_draft, earlier


class RecheckQueue(unittest.TestCase):
    def test_label_must_still_match_the_owners_draft_and_head(self):
        env = dict(GITHUB_REPOSITORY_OWNER="test", GITHUB_REPOSITORY="test/app", GITHUB_REPOSITORY_ID="42",
                   GITHUB_HEAD_REF="topic", RECHECK_SHA="a" * 40)
        head = dict(repo=dict(id=42, full_name="test/app"), ref="topic", sha="a" * 40)
        pr = dict(state="open", draft=True, base=dict(ref="main"), head=head, user=dict(login="test"),
                  labels=[dict(name="ios-recheck-home")])
        check_draft(pr, env, "home")
        check_draft(dict(pr, labels=[dict(name="ios-recheck-settings")]), env, "settings")
        for suite in ("settings", "pair", "dependencies", "anything"):
            with self.assertRaises(ValueError):
                check_draft(pr, env, suite)
        for change in [dict(state="closed"), dict(draft=False), dict(base=dict(ref="other")), dict(labels=[]),
                       dict(user=dict(login="other")), dict(head=dict(head, ref="other")),
                       dict(head=dict(head, sha="b" * 40)), dict(head=dict(head, repo=dict(id=43, full_name="test/app"))),
                       dict(head=dict(head, repo=dict(id=42, full_name="other/app")))]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                check_draft(dict(pr, **change), env, "home")

    def test_manual_and_label_requests_share_one_active_scope(self):
        row = dict(id=123, run_number=1, event="pull_request", actor=dict(login="test"), status="queued",
                   path=".github/workflows/ios-recheck.yml", head_repository=dict(full_name="test/app"),
                   head_branch="topic", head_sha="a" * 40, display_title="iPad recheck home")

        def match(**changes):
            return earlier([dict(row, **changes)], "test/app", "topic", "a" * 40, "home", 2)

        self.assertEqual(match(), 123)
        self.assertEqual(match(event="workflow_dispatch"), 123)
        self.assertIsNone(match(actor=dict(login="other")))
        self.assertIsNone(match(display_title="iPad recheck settings"))
        self.assertIsNone(match(head_sha="b" * 40))

    def test_match_only_an_earlier_active_request_of_the_same_scope(self):
        repo, sha = "test/app", "a" * 40
        row = dict(id=345, run_number=6, event="workflow_dispatch", status="in_progress",
                   path=".github/workflows/ios-recheck.yml", head_repository=dict(full_name=repo),
                   head_branch="main", head_sha=sha, display_title="iPad recheck editor")

        def match(*rows):
            return earlier(rows, repo, "main", sha, "editor", 7)

        self.assertEqual(match(row), 345)
        self.assertEqual(match(row, dict(row, id=123, run_number=2, status="queued")), 123)
        for change in [dict(status="completed"), dict(head_sha="b" * 40), dict(head_branch="topic"),
                       dict(head_repository=dict(full_name="other/fork")), dict(path="ios.yml"),
                       dict(display_title="iPad recheck home"), dict(run_number=7), dict(run_number=8),
                       dict(event="pull_request"), dict(id=None)]:
            with self.subTest(change=change):
                self.assertIsNone(match(dict(row, **change)))

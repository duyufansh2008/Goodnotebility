import unittest

from recheck_queue import earlier


class RecheckQueue(unittest.TestCase):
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

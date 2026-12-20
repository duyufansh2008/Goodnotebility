"""Real incident shapes, with synthetic object IDs and a read-only GitHub double."""
import copy
import os
from pathlib import Path
import unittest
from unittest.mock import patch

import batch_queue as q
import integration as ci

BASE, A, AB = "a"*40, "b"*40, "c"*40
T1, T2 = "d"*40, "e"*40


def row(n, *, base=BASE, tree=T1, published=False):
    head = f"{n:040x}"
    bot = dict(login="github-actions")
    ticket = dict(id=f"ticket-{n}", state="PENDING", description=f"等待拼批 #{n}",
                  targetUrl=q.RUNS + "55", creator=bot, createdAt="2026-12-20T12:00:00Z")
    if published:
        ticket.update(id="new", state="SUCCESS", targetUrl=q.RUNS + "99")
    status = dict(ticket=ticket, text=dict(creator=bot, state="SUCCESS"))
    page = dict(hasNextPage=False)
    return dict(number=n, title="修改", headRefName="feature", isDraft=False, baseRefOid=base,
                headRefOid=head, author=dict(login=ci.OWNER), headRepository=dict(nameWithOwner=q.REPO),
                updatedAt="2026-12-20T12:00:00Z", reviewDecision=None, mergeStateStatus="CLEAN",
                mergeable="MERGEABLE", labels=dict(nodes=[], pageInfo=page),
                files=dict(nodes=[dict(path=f"ios/MilesWrite/App/Test{n}.swift")], pageInfo=page),
                potentialMergeCommit=dict(tree=dict(oid=tree), oid="9"*40,
                    parents=dict(totalCount=2, nodes=[dict(oid=base), dict(oid=head)])),
                commits=dict(nodes=[dict(commit=dict(oid=head, status=status))]))


def github(path):
    if path.startswith("git/commits/"):
        sha = path.split("/")[-1]
        parent, tree = {A: (BASE, T1), AB: (A, T2)}[sha]
        return dict(sha=sha, parents=[dict(sha=parent)], tree=dict(sha=tree))
    n = int(path.split("/")[-1])
    repo = dict(full_name=q.REPO)
    return dict(number=n, merged_at="2026", merge_commit_sha=A if n == 328 else AB,
                head=dict(repo=repo, sha=row(n)["headRefOid"]), base=dict(ref="main", repo=repo))


class Integration(unittest.TestCase):
    def setUp(self):
        self.pending = {n: row(n) for n in (328, 330)}
        self.green = {n: row(n, published=True) for n in self.pending}
        members = list(q.ready(BASE, self.pending).values())
        self.order = dict(id="batch", members=members, base=BASE, run=99, trees=[T1, T2])
        self.result = dict(id="batch", passed=[328, 330], trees=[T1, T2], tree=T2)
        self.prior = self.order, self.result, "verified"

    def test_328_330_protected_even_as_329_and_331_arrive(self):
        rows = {**self.green, 329: row(329), 331: row(331)}
        for _ in range(2):
            with patch.object(ci, "previous", return_value=self.prior), patch.object(q, "snapshot", return_value=rows), \
                    patch.object(ci, "report") as report, patch.object(ci.auto_batch, "prepare") as prepare:
                ci.select(BASE)
                prepare.assert_not_called()
                record = report.call_args.args[2]
                self.assertEqual(record["state"], "awaiting_merge")
                self.assertEqual(record["next_pr"], 328)
                self.assertEqual(record["order"], [328, 330])

    def test_expected_prefix_then_complete_and_no_early_reuse(self):
        rows = {330: row(330, base=A, tree=T2, published=True), 331: row(331, base=A)}
        state = ci.evaluate(A, rows, self.prior, github)
        self.assertEqual((state["state"], state["next_pr"], state["expected_tree"]), ("integrating", 330, T2))
        self.assertEqual(ci.evaluate(AB, {}, self.prior, github)["state"], "completed")
        rows[330]["potentialMergeCommit"]["tree"]["oid"] = "7"*40
        self.assertEqual(ci.evaluate(A, rows, self.prior, github)["reason"], "unexpected_prefix_tree")

    def test_329_inserted_and_335_main_move_never_publish_unrelated_success(self):
        for changed in (dict(number=329), dict(number=335), dict(merge_commit_sha=AB),
                        dict(head=dict(sha="0"*40)), dict(merged_at=None)):
            def get(path):
                return dict(github(path), **changed) if path.startswith("pulls/") else github(path)
            self.assertEqual(ci.evaluate(A, self.green, self.prior, get)["reason"], "baseline_changed")
        with patch.object(ci, "read", return_value=dict(object=dict(sha=A))), patch.object(q, "post") as post:
            with self.assertRaises(q.BaselineChanged):
                ci.publish(BASE, self.pending, self.order, self.result)
            post.assert_not_called()

    def test_new_head_review_change_or_withdrawal_invalidates_entire_combination(self):
        for change in (dict(isDraft=True), dict(headRefOid="f"*40), dict(reviewDecision="CHANGES_REQUESTED"),
                       dict(mergeable="CONFLICTING"), dict(title="【紧急】修复")):
            rows = {**self.green, 330: dict(self.green[330], **change)}
            self.assertEqual(ci.evaluate(BASE, rows, self.prior)["state"], "invalidated")
        self.assertEqual(ci.evaluate(BASE, {328: self.green[328]}, self.prior)["state"], "invalidated")
        rows = copy.deepcopy(self.green)
        rows[330]["mergeable"] = "UNKNOWN"
        self.assertEqual(ci.evaluate(BASE, rows, self.prior)["reason"], "preview_pending")

    def test_interrupted_publish_only_writes_missing_status_and_duplicate_is_noop(self):
        rows = {328: self.green[328], 330: self.pending[330]}
        self.assertEqual(ci.evaluate(BASE, rows, self.prior)["state"], "verified")
        with patch.object(ci, "read", return_value=dict(object=dict(sha=BASE))), patch.object(q, "post") as post:
            self.assertTrue(ci.publish(BASE, rows, self.order, self.result))
            self.assertTrue(ci.publish(BASE, self.green, self.order, self.result))
            post.assert_called_once()
            self.assertEqual(post.call_args.args[:2], (rows[330]["headRefOid"], "success"))

    def test_wrong_attempt_order_or_tree_and_partial_failure(self):
        for edit in (dict(id="different"), dict(passed=[330, 328]), dict(tree=T1), dict(trees=[BASE, T2])):
            with self.assertRaises(ValueError):
                ci.group(self.order, dict(self.result, **edit))
        partial = dict(self.result, passed=[330], trees=[T1], tree=T1)
        with patch.object(ci, "read", return_value=dict(object=dict(sha=BASE))), patch.object(q, "post") as post:
            ci.publish(BASE, self.pending, self.order, partial)
            self.assertEqual([call.args[1] for call in post.call_args_list], ["failure", "success"])
        self.assertEqual(ci.evaluate(BASE, self.green, (self.order, partial, "verified"))["order"], [330])

    def test_runner_offline_is_selected_not_passed_and_cancel_releases_it(self):
        run = dict(status="in_progress", run_attempt=1, head_sha=BASE, path=ci.WORKFLOW, head_branch="main",
                   repository=dict(full_name=ci.REPO, private=True), head_repository=dict(full_name=ci.REPO, private=True),
                   event="schedule", actor=dict(login=ci.OWNER), triggering_actor=dict(login=ci.OWNER))
        for status, job, expected in [("in_progress", "queued", "selected"), ("in_progress", "in_progress", "testing"),
                                      ("completed", "queued", "invalidated")]:
            with patch.object(ci, "read", side_effect=[
                    dict(artifacts=[dict(expired=False, workflow_run=dict(id=99))]), dict(run, status=status),
                    dict(jobs=[dict(name="native", status=job)])]), \
                    patch.object(ci, "load_artifact", return_value=dict(self.order, schema=1, attempt=1)):
                self.assertEqual(ci.previous()[2], expected)
        self.assertFalse(ci.trusted(dict(run, event="pull_request")))

    def test_handoff_expires_without_releasing_a_running_batch(self):
        with patch.dict(os.environ, HOLD_UNTIL="1100"), patch.object(ci.time, "time", return_value=1000), \
                patch.object(ci, "previous", return_value=None), patch.object(q, "snapshot", return_value=self.pending), \
                patch.object(ci, "report") as report, patch.object(ci.auto_batch, "prepare") as prepare:
            ci.select(BASE)
            self.assertEqual(report.call_args.args[2]["reason"], "scheduled_handoff")
            prepare.assert_not_called()
            os.environ["HOLD_UNTIL"] = "999"
            prepare.side_effect = q.BaselineChanged("new base")
            with self.assertRaises(q.BaselineChanged):
                ci.select(BASE)
            prepare.assert_called_once()

    def test_window_only_for_recent_compatible_companion(self):
        first, other = self.order["members"]
        now = first["time"] + 15
        self.assertEqual(ci.short_wait([first], self.pending, now, 75), 60)
        for group, rows, clock in [([first, other], self.pending, now), ([dict(first, solo=True)], self.pending, now),
                                   ([first], {328: row(328)}, now), ([first], self.pending, now + 100),
                                   ([first], {330: dict(row(330), files=row(328)["files"])}, now)]:
            self.assertEqual(ci.short_wait(group, rows, clock, 75), 0)

    def test_329_new_head_does_not_wait_for_old_device_or_cancel_shared_work(self):
        workflows = Path(__file__).resolve().parents[2] / ".github/workflows"
        ios = (workflows / "ios.yml").read_text()
        device = ios.split("  verify-device:\n")[1].split("  build:\n")[0]
        self.assertIn("needs: plan", device)
        self.assertNotIn("needs: [plan, simulator]", device)
        self.assertIn("- *require-current", device)
        self.assertNotIn("secrets.", device)
        self.assertIn("ios/ci/package.sh verify", device)
        self.assertIn("format('pr-{0}', github.event.pull_request.number)", ios)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request'", ios)
        auto = (workflows / "ios-auto-batch.yml").read_text()
        self.assertIn("cancel-in-progress: false", auto)
        self.assertNotIn("queue: max", auto)

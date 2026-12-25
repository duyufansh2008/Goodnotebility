"""Synthetic GitHub evidence only. Never send mutations from CI."""
import unittest
from unittest.mock import patch

import auto_merge as m

BASE, HEAD, TREE = "a"*40, "b"*40, "c"*40
STAMP = "2026-12-20T12:00:00Z"
START = m.timestamp(STAMP)
WEB = "Web, server and shared resources"
IOS = "Goodnotebility iOS"


def check(job="static", name=WEB, conclusion="SUCCESS"):
    run = dict(databaseId=3, event="pull_request", workflow=dict(name=name))
    return dict(name=job, status="COMPLETED", conclusion=conclusion, completedAt=STAMP,
                checkSuite=dict(status="COMPLETED", conclusion="SUCCESS", workflowRun=run))


def status(context=m.DESCRIPTION):
    return dict(context=context, state="SUCCESS", targetUrl=m.RUNS + "8",
                creator=dict(login="github-actions"), createdAt=STAMP)


def pr(*checks):
    page = dict(hasNextPage=False)
    contexts = dict(nodes=[status(), *checks], pageInfo=page)
    commit = dict(oid=HEAD, statusCheckRollup=dict(state="SUCCESS", contexts=contexts))
    return dict(number=1, updatedAt=STAMP, headRefOid=HEAD, isDraft=False, baseRefName="main",
                author=dict(login=m.OWNER), headRepository=dict(databaseId=m.REPO_ID, nameWithOwner=m.REPO),
                mergeable="MERGEABLE", mergeStateStatus="CLEAN", reviewDecision=None,
                latestOpinionatedReviews=dict(nodes=[], pageInfo=page), commits=dict(nodes=[dict(commit=commit)]),
                potentialMergeCommit=dict(tree=dict(oid=TREE), parents=dict(totalCount=2,
                    nodes=[dict(oid=BASE), dict(oid=HEAD)])))


def queue():
    return dict(schema=1, main=BASE, repository=m.REPO, observed_at=START + 260,
                batch=dict(state="completed"), ready=[], next=None)


class AutoMergeTests(unittest.TestCase):
    def test_no_description_only_draft_fork_stale_head_or_review(self):
        self.assertIsNone(m.green(pr()))
        for change in [dict(isDraft=True), dict(headRepository=None), dict(headRefOid=BASE),
                       dict(mergeStateStatus="DIRTY"), dict(reviewDecision="CHANGES_REQUESTED"),
                       dict(author=dict(login="outsider")), dict(baseRefName="release")]:
            self.assertIsNone(m.green(dict(pr(check()), **change)))

    def test_jobs_must_finish_and_planned_skips_are_limited(self):
        for result in ("CANCELLED", "FAILURE", "SKIPPED", None):
            self.assertIsNone(m.green(pr(check(conclusion=result))))
        pending = check()
        pending["checkSuite"]["status"] = "IN_PROGRESS"
        self.assertIsNone(m.green(pr(pending)))
        self.assertIsNotNone(m.green(pr(check(), check("verify", conclusion="SKIPPED"))))
        self.assertIsNone(m.green(pr(check(), dict(status(m.BATCH), state="PENDING"))))

    def test_required_work_per_path(self):
        web = {WEB: (1, dict(static="SUCCESS", verify="SKIPPED"))}
        self.assertFalse(m.coverage([("M", "server/app.ts")], None, web))
        web[WEB][1]["verify"] = "SUCCESS"
        self.assertTrue(m.coverage([("M", "src/app.ts")], None, web))
        ios = {IOS: (2, dict(plan="SUCCESS", simulator="SKIPPED"))}
        diff = [("M", "ios/MilesWrite/App/Board.swift")]
        self.assertFalse(m.coverage(diff, None, ios))
        ios[IOS][1]["enqueue"] = "SUCCESS"
        self.assertFalse(m.coverage(diff, None, ios))
        self.assertTrue(m.coverage(diff, m.RUNS + "8", ios))
        ios[IOS][1].update(enqueue="SKIPPED", simulator="SUCCESS")
        self.assertTrue(m.coverage(diff, None, ios))
        self.assertFalse(m.coverage([("A", diff[0][1])], None, ios))

    def test_packaging_script_requires_device_build_before_merge(self):
        diff = [("M", "ios/ci/package.sh")]
        web = {WEB: (1, dict(static="SUCCESS", verify="SKIPPED"))}
        for device_job in ("build", "verify-device"):
            ios = {IOS: (2, dict(plan="SUCCESS", **{device_job: "SUCCESS"}))}
            with self.subTest(device_job=device_job):
                self.assertTrue(m.coverage(diff, None, {**web, **ios}))
        self.assertFalse(m.coverage(diff, None, {**web, IOS: (2, dict(plan="SUCCESS"))}))
        self.assertFalse(m.coverage(diff, None, {**web, IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS"))}))
        self.assertFalse(m.coverage(diff, None, {IOS: (2, dict(plan="SUCCESS", build="SUCCESS"))}))

    def test_default_test_targets_require_static_checks_and_both_native_jobs(self):
        for path in m.pr_scope.TEST_TARGET_FILES:
            diff = [("M", path)]
            jobs = {WEB: (1, dict(static="SUCCESS")),
                    IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS", build="SUCCESS"))}
            self.assertTrue(m.coverage(diff, None, jobs))
            for workflow, (run, checks) in jobs.items():
                for job in checks:
                    with self.subTest(path=path, missing=job):
                        skipped = {**jobs, workflow: (run, {**checks, job: "SKIPPED"})}
                        self.assertFalse(m.coverage(diff, None, skipped))

    def test_order_and_actual_verdict(self):
        rows = {1: pr(check("plan", IOS), check("enqueue", IOS), status(m.BATCH))}
        ready = {1: m.green(rows[1])}
        q = queue()
        self.assertIsNone(m.choose(q, BASE, rows, ready, START + 301))
        q["batch"] = dict(state="awaiting_merge", run=8, order=[1], integrated=0, next_pr=1,
                          members=[dict(pr=1, head=HEAD)], expected_tree=TREE, trees=[TREE],
                          result=dict(passed=[1]))
        q["next"] = dict(pr=1, head=HEAD, tree=TREE, action="confirm_authorization", preview_source="github")
        self.assertEqual(m.choose(q, BASE, rows, ready, START + 301), (1, TREE))
        q["batch"]["result"]["passed"] = [2]
        self.assertIsNone(m.choose(q, BASE, rows, ready, START + 301))

    def test_no_early_write_or_queue_jump_and_recheck_after_activity(self):
        original = pr(check())
        for age, state, final in [(299, "completed", original), (301, "testing", original),
                                  (301, "completed", dict(original, updatedAt="2026-12-20T12:04:55Z")),
                                  (301, "completed", dict(original, headRefOid=TREE)), (301, "completed", original)]:
            q = queue()
            q["batch"]["state"] = state
            with (patch.object(m, "snapshot", side_effect=[(BASE, {1: original}), (BASE, {1: final})]),
                  patch.object(m, "inspect_queue", return_value=q), patch.object(m, "enabled", return_value=True),
                  patch.object(m, "files", return_value=[("M", "tools/ci/auto_merge.py")]),
                  patch.object(m, "verified_runs", return_value=True), patch.object(m.time, "sleep"),
                  patch.object(m.time, "time", return_value=START + age), patch.object(m, "Path") as path,
                  patch.object(m, "api", side_effect=[dict(merged=True, sha=HEAD),
                      dict(sha=HEAD, tree=dict(sha=TREE), parents=[dict(sha=BASE)])]) as api):
                path.return_value.exists.return_value = False
                m.main()
                if age >= 300 and state == "completed" and final == original:
                    self.assertEqual(api.call_args_list[0].args, ("pulls/1/merge", "-X", "PUT", "-f",
                                                               "sha=" + HEAD, "-f", "merge_method=squash"))
                    path.return_value.unlink.assert_called_once()
                else:
                    api.assert_not_called()

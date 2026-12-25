"""Real incident shapes, with synthetic object IDs and a read-only GitHub double."""
import copy
import json
import os
from pathlib import Path
import subprocess
import tempfile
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
                baseRef=dict(target=dict(oid=base)),
                headRefOid=head, author=dict(login=ci.OWNER),
                headRepository=dict(databaseId=q.REPO_ID, nameWithOwner=q.REPO),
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
        rows[330]["potentialMergeCommit"] = None
        self.assertEqual(ci.evaluate(BASE, rows, self.prior)["next_pr"], 328)
        rows[330]["reviewDecision"] = "CHANGES_REQUESTED"
        self.assertEqual(ci.evaluate(BASE, rows, self.prior)["state"], "invalidated")

    def stale_front(self):
        rows = copy.deepcopy(self.green)
        for pr in rows.values():
            pr["baseRefOid"] = "9"*40
            pr["potentialMergeCommit"]["parents"]["nodes"][0]["oid"] = "9"*40
            pr["potentialMergeCommit"]["tree"]["oid"] = "0"*40
        repo = dict(full_name=q.REPO)
        rest = dict(number=328, state="open", draft=False, mergeable=True,
                    base=dict(repo=repo, sha="9"*40, ref="main"),
                    head=dict(repo=repo, sha=rows[328]["headRefOid"]))
        return rows, rest

    def test_50643759240_50643867915_rebuild_only_front_and_never_return_stale_sha(self):
        rows, rest = self.stale_front()
        record = ci.evaluate(BASE, rows, self.prior)
        self.assertEqual(record["reason"], "preview_pending")
        with patch.object(ci, "request_preview", return_value=rest) as request, \
                patch.object(ci.time, "sleep"), patch.object(q, "snapshot", return_value=rows), \
                patch.object(ci.auto_batch, "fetch_members"), patch.object(ci, "hydrate_batch_blobs"), \
                patch.object(ci.auto_batch, "candidate", return_value=dict(prefix_trees=[T1])) as rebuild:
            _, result = ci.refresh_front(BASE, rows, self.prior, record)
            self.assertEqual(request.call_count, 2)
            self.assertEqual(rebuild.call_args.args[2], [328])
            step = ci.next_step(result, rows)
            self.assertEqual((result["state"], step["pr"], step["tree"]), ("awaiting_merge", 328, T1))
            self.assertEqual(step["preview_source"], "pinned_merge_tree")
            self.assertIsNone(step["preview"])
            rebuild.return_value = dict(prefix_trees=[T2])
            self.assertEqual(ci.refresh_front(BASE, rows, self.prior, record)[1]["state"], "invalidated")
            rebuild.return_value = dict(prefix_trees=[T1])
            q.snapshot.side_effect = [rows, rows, {328: rows[328], 330: dict(rows[330], headRefOid=AB)}]
            self.assertEqual(ci.refresh_front(BASE, rows, self.prior, record)[1]["reason"], "withdrawn_or_updated")

    @patch("batch_queue.time.sleep")
    @patch("batch_queue.subprocess.check_output")
    def test_50648113501_transient_read_retries_stop_before_writes(self, get, sleep):
        path = "actions/runs/50641476040/artifacts?name=ios-verdict-v1"
        tls = subprocess.CalledProcessError(1, "gh", stderr=b"net/http: TLS handshake timeout")
        get.side_effect = [tls, subprocess.TimeoutExpired("gh", 30), b'{"artifacts":[]}']
        self.assertEqual(ci.read(path), {"artifacts": []})
        self.assertEqual([c.args for c in sleep.call_args_list], [(1,), (2,)])
        self.assertEqual(get.call_count, 3)
        get.reset_mock()
        get.side_effect = tls
        with self.assertRaises(subprocess.CalledProcessError):
            ci.read(path)
        self.assertEqual(get.call_count, 3)
        get.reset_mock()
        get.side_effect = subprocess.CalledProcessError(1, "gh", stderr=b"HTTP 403")
        with self.assertRaises(subprocess.CalledProcessError):
            ci.read(path)
        get.assert_called_once()
        with patch.object(q.subprocess, "run", side_effect=tls) as post:
            with self.assertRaises(subprocess.CalledProcessError):
                q.post(BASE, "pending", "msg", 100)
            post.assert_called_once()

    def test_refresh_success_timeout_conflict_and_retry(self):
        rows, rest = self.stale_front()
        record = ci.evaluate(BASE, rows, self.prior)
        with patch.object(ci, "request_preview", return_value=rest) as request, \
                patch.object(ci.time, "sleep"), patch.object(q, "snapshot", return_value=rows), \
                patch.object(ci.auto_batch, "fetch_members") as fetch:
            request.side_effect = subprocess.TimeoutExpired("gh", 8)
            _, stopped = ci.refresh_front(BASE, rows, self.prior, record)
            self.assertEqual((request.call_count, stopped["reason"]), (2, "preview_timeout"))
            self.assertIsNone(ci.next_step(stopped, rows))
            request.side_effect = None
            request.return_value = dict(rest, mergeable=False)
            self.assertEqual(ci.refresh_front(BASE, rows, self.prior, record)[1]["reason"], "preview_conflict")
            request.return_value = rest
            q.snapshot.return_value = {328: self.green[328], 330: rows[330]}
            _, current = ci.refresh_front(BASE, rows, self.prior, record)
            self.assertEqual((current["next_pr"], current["preview_source"]), (328, "github"))
            q.snapshot.return_value = rows
            rest["base"]["sha"] = BASE
            rest["merge_commit_sha"] = AB
            commit = dict(sha=AB, parents=[dict(sha=BASE), rest["head"]], tree=dict(sha=T1))
            with patch.object(ci, "read", return_value=commit):
                _, current = ci.refresh_front(BASE, rows, self.prior, record)
                self.assertEqual((current["preview"], current["preview_source"]), (AB, "github_rest"))
                commit["tree"]["sha"] = T2
                self.assertEqual(ci.refresh_front(BASE, rows, self.prior, record)[1]["state"], "invalidated")
            fetch.assert_not_called()

    def test_conflict_deferred_but_later_clean_member_keeps_order(self):
        rows = {**self.pending, 331: row(331)}
        conflict = subprocess.CalledProcessError(1, "merge-tree", output=b"tree\n100644 blob 1\tios/CHANGELOG.md\n")
        with tempfile.TemporaryDirectory() as directory, patch.object(ci, "summary"), \
                patch.dict(os.environ, GITHUB_OUTPUT=directory+"/out", RUNNER_TEMP=directory,
                           GITHUB_RUN_ID="123", GITHUB_RUN_ATTEMPT="1"), \
                patch.object(ci, "previous", return_value=None), patch.object(q, "snapshot", return_value=rows), \
                patch.object(ci.auto_batch, "prepare"), patch.object(q, "post") as post, \
                patch.object(ci.auto_batch, "candidate", side_effect=[ci.MergeConflict(330, conflict),
                    dict(prefix_trees=[T1, T2], plan_sha256="0"*64)]):
            ci.select(BASE)
            order = json.loads((Path(directory) / "ios-order-v1.json").read_text())
            self.assertEqual(order["order"], [328, 331])
            self.assertEqual(order["deferred"], [dict(pr=330, reason="changelog_conflict")])
            self.assertEqual(json.loads((Path(directory) / "queue.json").read_text())["waiting"], [330])
            post.assert_not_called()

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
        repo = dict(id=q.REPO_ID, full_name=ci.REPO, private=False)
        run = dict(status="in_progress", run_attempt=1, head_sha=BASE, path=ci.WORKFLOW, head_branch="main",
                   repository=repo, head_repository=repo,
                   event="schedule", actor=dict(login=ci.OWNER), triggering_actor=dict(login=ci.OWNER))
        for status, job, expected in [("in_progress", "queued", "selected"), ("in_progress", "in_progress", "testing"),
                                      ("completed", "queued", "invalidated")]:
            with patch.object(ci, "read", side_effect=[
                    dict(artifacts=[dict(expired=False, workflow_run=dict(id=99))]), dict(run, status=status),
                    dict(jobs=[dict(name="native", status=job)])]), \
                    patch.object(ci, "load_artifact", return_value=dict(self.order, schema=1, attempt=1)):
                self.assertEqual(ci.previous()[2], expected)
        self.assertFalse(ci.trusted(dict(run, event="pull_request")))
        self.assertFalse(ci.trusted(dict(run, head_repository=dict(repo, id=123))))
        self.assertFalse(ci.trusted(dict(run, repository=None)))
        self.assertFalse(ci.trusted(dict(run, triggering_actor=dict(login="other"))))
        self.assertTrue(ci.trusted(dict(run, repository=dict(repo, private=True))))
        for change in [dict(headRepository=None), dict(headRepository=dict(nameWithOwner=q.REPO, databaseId=123)),
                       dict(author=dict(login="other"))]:
            self.assertIsNone(q.entry(dict(row(330), **change), BASE))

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
        self.assertIn("python3 -B ci/native_slot.py device", device)
        self.assertIn("format('pr-{0}', github.event.pull_request.number)", ios)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request'", ios)
        auto = (workflows / "ios-auto-batch.yml").read_text()
        self.assertIn("cancel-in-progress: false", auto)
        self.assertNotIn("queue: max", auto)

    def test_native_job_leaves_time_for_evidence_and_cleanup(self):
        workflow = (Path(__file__).resolve().parents[2] / ci.WORKFLOW).read_text()
        native, publish = workflow.split("\n  native:\n", 1)[1].split("\n  publish:\n", 1)
        job, *steps = native.split("\n      - ")
        tests, = [step for step in steps if "\n        id: tests\n" in step]
        self.assertIn("\n    timeout-minutes: 110\n", job)
        self.assertIn("\n        timeout-minutes: 100\n", tests)
        self.assertIn("run: python3 -B tools/ci/auto_batch.py run", tests)
        self.assertIn("!cancelled()", publish.split("\n  replay:", 1)[0])

    def test_failed_native_job_cannot_publish_even_a_complete_result_as_success(self):
        env = dict(GITHUB_REPOSITORY=ci.REPO, GITHUB_REF="refs/heads/main", GITHUB_SHA=BASE,
                   GITHUB_RUN_ID="99", GITHUB_RUN_ATTEMPT="1", ORDER=json.dumps(dict(self.order, attempt=1)),
                   JOB="failure", RESULT=json.dumps(self.result))
        with patch.dict(os.environ, env), patch.object(ci.sys, "argv", ["integration.py", "publish"]), \
                patch.object(q, "snapshot", return_value=self.pending), patch.object(ci, "summary"), \
                patch.object(ci, "read", return_value=dict(object=dict(sha=BASE))), patch.object(q, "post") as post:
            with self.assertRaisesRegex(ValueError, "batch failed"):
                ci.main()
        self.assertEqual([call.args[1] for call in post.call_args_list], ["failure", "failure"])

    def test_legacy_base_requires_matching_live_ref_and_rebuilt_tree(self):
        old = row(328, base="9"*40)
        self.assertFalse(q.ready(BASE, {328: old}))
        old["baseRef"] = dict(target=dict(oid=BASE))
        self.assertIsNone(q.entry(old, BASE))
        candidate = q.ready(BASE, {328: old})[328]
        self.assertIsNone(candidate["merge"])
        self.assertIsNone(candidate["tree"])
        with patch.object(ci.auto_batch, "snapshot", return_value={328: old}), \
                patch.object(ci.auto_batch, "hydrate_batch_blobs", return_value=0), \
                patch.object(ci.auto_batch, "fetch_members"), patch.object(ci, "summary"), \
                patch.object(ci.auto_batch, "summary"), \
                patch.object(ci.auto_batch.subprocess, "check_output", return_value=(T2+"\n").encode()) as merge:
            ci.auto_batch.prepare(BASE, [candidate])
        self.assertEqual(merge.call_args.args[0][-2:], [BASE, candidate["head"]])
        self.assertEqual(candidate["tree"], T2)
        self.assertTrue(q.matches(old, BASE, candidate))
        self.assertFalse(q.matches(row(328), BASE, candidate))
        self.assertTrue(q.matches(row(328, tree=T2), BASE, candidate))
        self.assertFalse(q.matches(dict(old, isDraft=True), BASE, candidate))

    def test_new_compatible_pair_may_only_extend_the_proven_front(self):
        rows = {**self.green, 331: row(331), 332: row(332), 333: row(333)}
        state = ci.evaluate(BASE, rows, self.prior)
        ready = q.choose(q.ready(BASE, rows).values())
        with patch.dict(os.environ, LOOKAHEAD="true"):
            predicted = ci.extend(state, ready, rows, BASE)
            self.assertEqual([m["pr"] for m in predicted], [328, 330, 331, 332])
            self.assertEqual(ci.extend(state, [dict(ready[0], solo=True)], rows, BASE), [])
            self.assertEqual(ci.extend(state, [dict(ready[0], paths=predicted[0]["paths"])], rows, BASE), [])
            self.assertEqual(ci.extend(state, [dict(ready[0], paths=["ios/MilesWriteTests/X.swift"])], rows, BASE), [])
            self.assertEqual(ci.extend(dict(state, parent={"run": 1}), ready, rows, BASE), [])
            rows[328]["reviewDecision"] = "REVIEW_REQUIRED"
            self.assertEqual(ci.extend(state, ready, rows, BASE), [])
        with patch.dict(os.environ, LOOKAHEAD="false"):
            self.assertEqual(ci.extend(state, ready, rows, BASE), [])

    def test_prediction_has_no_authority_before_parent_lands_or_on_wrong_tree(self):
        head = row(331, base=AB, tree="f"*40)
        member = q.entry(row(331), BASE)
        order = dict(self.order, id="child", run=100, members=self.order["members"]+[member],
                     parent=dict(order=[328, 330], id="batch", run=99),
                     order=[328, 330, 331], trees=[T1, T2, "f"*40])
        result = dict(id="child", passed=order["order"], trees=order["trees"], tree="f"*40)
        child = order, result, "verified"
        rows = {**self.green, 331: row(331)}
        with patch.object(ci, "previous", side_effect=[child, self.prior]), patch.object(q, "snapshot", return_value=rows), \
                patch.object(ci, "report") as report, patch.object(ci, "publish") as write:
            ci.select(BASE)
            write.assert_not_called()
            self.assertEqual(report.call_args.args[2]["next_pr"], 328)
        self.assertEqual(ci.evaluate(AB, {331: head}, child, github)["state"], "verified")
        self.assertEqual(ci.remaining(order, {331: head}, AB)["trees"], ["f"*40])
        self.assertIsNone(ci.remaining(order, {}, AB))
        head["potentialMergeCommit"]["tree"]["oid"] = T1
        self.assertEqual(ci.evaluate(AB, {331: head}, child, github)["reason"], "unexpected_prefix_tree")

    def test_status_reports_device_wait_and_active_simulator_without_host_names(self):
        run = dict(id=42, path=".github/workflows/ios.yml", run_attempt=1, head_repository=dict(full_name=q.REPO))
        jobs = [dict(id=1, name="simulator", status="in_progress", runner_id=25, runner_name="do not publish",
                     labels=["miles-sim-2"], created_at="now", started_at="now",
                     steps=[dict(number=7, name="do not publish", status="in_progress", started_at="later")]),
                dict(id=2, name="verify-device", status="queued", runner_id=0,
                     labels=["miles-ci"], created_at="now", started_at="now")]
        def read(path):
            if "status=pending&" in path or "status=in_progress&" in path:
                return dict(total_count=1, workflow_runs=[run])
            if "status=" in path:
                return dict(total_count=0, workflow_runs=[])
            return dict(total_count=2, jobs=jobs)
        with patch.object(ci, "read", side_effect=read):
            resources = ci.resources()
        self.assertEqual([j["status"] for j in resources], ["in_progress", "queued"])
        self.assertNotIn("do not publish", str(resources))
        self.assertEqual((resources[0]["step"], resources[0]["step_started_at"]), (7, "later"))
        self.assertIsNone(resources[1]["started_at"])
        self.assertIsNone(resources[1]["runner_id"])
        self.assertEqual(ci.next_step(ci.evaluate(BASE, self.green, self.prior), self.green)["pr"], 328)
        self.assertIsNone(ci.next_step(dict(state="testing"), self.green))

    def test_resource_summary_counts_jobs_per_requested_label_and_links_to_real_steps(self):
        timestamp = "2026-01-01T00:00:00Z"
        job = dict(run=70, job=1, labels=["miles-sim-2"], status="queued", queued_at=timestamp,
                   task="do not publish", started_at=None, step=None, step_started_at=None)
        jobs = [job, dict(job, job=2, status="pending", queued_at="2026-01-01T08:00:15+08:00"),
                dict(job, job=3, status="in_progress", labels=["miles-simulator"],
                     step=7, step_started_at="2026-01-01T00:00:20Z"),
                dict(job, job=4, status="waiting", labels=["miles-ci"], queued_at=None)]
        with patch.object(ci, "summary") as show:
            by_label = ci.resource_summary(jobs, 1767225660)
        self.assertEqual(by_label["miles-sim-2"], dict(running=0, waiting=2, longest_wait_job=1,
                                                     longest_wait_seconds=60))
        self.assertEqual(by_label["miles-simulator"]["running"], 1)
        self.assertIsNone(by_label["miles-ci"]["longest_wait_seconds"])
        self.assertEqual(by_label["miles-ci"]["waiting"], 1)
        output = " ".join(call.args[0] for call in show.call_args_list)
        self.assertIn("runs/70/job/1", output)
        self.assertIn("步骤 7，该步骤已运行 40 秒", output)
        self.assertIn("【共享模拟器】", output)
        self.assertNotIn("do not publish", output)
        with patch.object(ci, "summary") as show:
            self.assertEqual(ci.resource_summary([], 0), {})
            show.assert_called_once()

    def test_queued_listener_cannot_hide_a_primary_in_a_pending_run(self):
        run = dict(id=43, path=".github/workflows/ios.yml", run_attempt=2, head_repository=dict(full_name=q.REPO))
        ignored = dict(run, id=9, head_repository=None)
        def read(path):
            if "status=pending&" in path:
                if path.endswith("page=1"):
                    return dict(total_count=101, workflow_runs=[ignored] * 100)
                return dict(total_count=101, workflow_runs=[run])
            if "status=" in path:
                return dict(total_count=0, workflow_runs=[])
            self.assertEqual(path, "actions/runs/43/attempts/2/jobs?per_page=100")
            return dict(total_count=2, jobs=[
                dict(id=3, name="simulator", labels=["miles-sim-2"], status="in_progress",
                     runner_id=25, created_at="now", started_at="later"),
                dict(id=4, name="ui-ready", labels=["miles-light"], status="pending")])
        with patch.object(ci, "read", side_effect=read):
            self.assertEqual([j["job"] for j in ci.resources()], [3])

    def test_only_legacy_pass_on_another_base_is_reenrolled(self):
        rows = {n: row(n, published=True) for n in [328, 330]}
        for v in rows.values():
            ci.ticket(v)["description"] = "离线回归与设备验证通过 [328,330]"
        with patch.object(ci, "read", return_value=dict(status="completed", head_sha=A)), \
                patch.object(ci, "trusted", return_value=True), patch.object(q, "post") as post, \
                patch.dict(os.environ, GITHUB_RUN_ID="78"), patch.object(ci, "summary"):
            self.assertTrue(ci.legacy(BASE, rows, {328}))
            post.assert_called_once_with(rows[330]["headRefOid"], "pending", "等待拼批 #330", "78")
            self.assertFalse(ci.legacy(A, rows, set()))

"""Synthetic GitHub evidence only. Never send mutations from CI."""
from copy import deepcopy
import unittest
from pathlib import Path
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
    return dict(number=1, title="修正按钮", headRefName="fix/toolbar", labels=dict(nodes=[], pageInfo=page),
                updatedAt=STAMP, headRefOid=HEAD, isDraft=False, baseRefName="main",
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
        self.assertFalse(m.coverage([("M", "server/app.ts")], None, web, pr()))
        web[WEB][1]["verify"] = "SUCCESS"
        self.assertTrue(m.coverage([("M", "src/app.ts")], None, web, pr()))
        ios = {IOS: (2, dict(plan="SUCCESS", simulator="SKIPPED"))}
        diff = [("M", "ios/MilesWrite/Canvas/DeskLayout.swift")]
        self.assertFalse(m.coverage(diff, None, ios, pr()))
        ios[IOS][1]["enqueue"] = "SUCCESS"
        self.assertFalse(m.coverage(diff, None, ios, pr()))
        self.assertTrue(m.coverage(diff, m.RUNS + "8", ios, pr()))
        ios[IOS][1].update(enqueue="SKIPPED", simulator="SUCCESS")
        with patch.object(m, "simulator_only", return_value=True):
            self.assertTrue(m.coverage(diff, None, ios, pr()))
            self.assertFalse(m.coverage([("A", diff[0][1])], None, ios, pr()))

    @patch.object(m, "simulator_only", return_value=True)
    def test_full_native_route_needs_device_even_for_modified_swift_and_tests(self, proof):
        ordinary = [("M", "ios/MilesWrite/Canvas/DeskLayout.swift")]
        tests = [("M", "ios/MilesWriteTests/PanelTests.swift")]
        risk = [("M", "ios/MilesWrite/Storage/BoardStore.swift")]
        ios = {IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS", build="SKIPPED", **{"verify-device": "SKIPPED"}))}
        self.assertTrue(m.coverage(ordinary, None, ios, pr()))
        self.assertTrue(m.coverage(tests, None, ios, pr()))
        self.assertTrue(m.coverage([("D", tests[0][1])], None, ios, pr()))  # batching disabled
        self.assertEqual(proof.call_count, 3)
        proof.reset_mock()
        for diff, candidate in [
                (risk, pr()), (risk + [("M", "docs/notes.md")], pr()),
                ([("M", "ios/MilesWriteTests/RecoveryTests.swift")], pr()),
                ([("M", f"ios/MilesWrite/Canvas/Panel{i}.swift") for i in range(11)], pr()),
                (ordinary, dict(pr(), title="【单独验证】修正按钮")),
                (ordinary, dict(pr(), headRefName="hotfix/toolbar")),
                (tests, dict(pr(), labels=dict(pageInfo=dict(hasNextPage=False), nodes=[dict(name="ios-solo")])))]:
            with self.subTest(diff=diff, title=candidate["title"], ref=candidate["headRefName"]):
                self.assertFalse(m.coverage(diff, None, ios, candidate))
                for job in ("build", "verify-device"):
                    verified = {IOS: (2, {**ios[IOS][1], job: "SUCCESS"})}
                    self.assertTrue(m.coverage(diff, None, verified, candidate))
        incomplete = dict(pr(), labels=dict(pageInfo=dict(hasNextPage=True), nodes=[]))
        self.assertFalse(m.coverage(ordinary, None, ios, incomplete))
        proof.assert_not_called()

    def test_direct_exemption_requires_successful_plan_for_same_run_and_head(self):
        label = "确认独立选测无需重复设备构建"
        workflow = (Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml").read_text()
        condition = workflow.split("- name: " + label + "\n", 1)[1].splitlines()[0]
        self.assertEqual(condition.strip(), "if: github.event_name == 'pull_request' && "
                         "steps.route.outputs.simulator == 'true' && steps.route.outputs.device == 'false' && "
                         "steps.batch.outputs.mode == 'direct'")
        ios = {IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS"))}
        plan = dict(run_id=2, head_sha=HEAD, name="plan", conclusion="success",
                    steps=[dict(name=label, conclusion="success")])
        ordinary = [("M", "ios/MilesWrite/Canvas/DeskLayout.swift"), ("M", "docs/notes.md")]
        with patch.object(m, "api", return_value=dict(total_count=1, jobs=[plan])) as api:
            self.assertTrue(m.coverage(ordinary, None, ios, pr()))
            api.assert_called_once_with("actions/runs/2/jobs?filter=latest&per_page=100")
            self.assertTrue(m.coverage(ordinary + [("A", "docs/screenshots/layout.png")], None, ios, pr()))
        for jobs, total in [([], 0), ([plan], 2), ([plan, plan], 2), ([dict(plan, run_id=3)], 1),
                            ([dict(plan, head_sha=BASE)], 1), ([dict(plan, conclusion="failure")], 1),
                            ([dict(plan, steps=[])], 1),
                            ([dict(plan, steps=[dict(name=label, conclusion="skipped")])], 1)]:
            with patch.object(m, "api", return_value=dict(total_count=total, jobs=jobs)):
                self.assertFalse(m.coverage(ordinary, None, ios, pr()))
                self.assertFalse(m.coverage([("M", "ios/MilesWrite/Search/SearchView.swift")], None, ios, pr()))
                self.assertFalse(m.coverage([("D", "ios/MilesWriteTests/PanelTests.swift")], None, ios, pr()))

    def test_native_evidence_must_come_from_the_native_workflow(self):
        repository = dict(id=m.REPO_ID, full_name=m.REPO)
        owner = dict(login=m.OWNER)
        run = dict(id=2, run_attempt=1, actor=owner, triggering_actor=owner, repository=repository, head_repository=repository,
                   path=".github/workflows/ios.yml", event="pull_request", head_sha=HEAD,
                   pull_requests=[dict(number=1, base=dict(ref="main"), head=dict(sha=HEAD))],
                   status="completed", conclusion="success")
        runs = {IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS"))}
        jobs = [dict(name=name, run_id=2, run_attempt=1, head_sha=HEAD, status="completed", conclusion="success")
                for name in ("plan", "simulator")]
        diagnostic = dict(run, path=".github/workflows/ios-recheck.yml")
        with patch.object(m, "api", side_effect=[run, dict(total_count=2, jobs=jobs), diagnostic]):
            self.assertTrue(m.verified_runs(pr(), runs))
            self.assertFalse(m.verified_runs(pr(), runs))

    def test_registration_cannot_substitute_for_a_full_route(self):
        ios = {IOS: (2, dict(plan="SUCCESS", enqueue="SUCCESS"))}
        ordinary = "ios/MilesWrite/Canvas/DeskLayout.swift"
        ticket = m.RUNS + "8"
        for diff in [[("M", "ios/MilesWrite/Storage/BoardStore.swift")],
                     [("M", ordinary), ("M", "docs/notes.md")], [("D", ordinary)]]:
            self.assertFalse(m.coverage(diff, ticket, ios, pr()))
        # An urgent label after registration still uses the verified singleton order.
        self.assertTrue(m.coverage([("M", ordinary)], ticket, ios, dict(pr(), title="【紧急】修正按钮")))

    def test_checked_exclusions_require_the_exact_plan_and_static_evidence(self):
        label = "确认工程排除项或回执查询无需模拟器"
        workflow = (Path(__file__).resolve().parents[2] / ".github/workflows/ios.yml").read_text()
        condition = workflow.split("- name: " + label + "\n", 1)[1].splitlines()[0]
        self.assertEqual(condition.strip(), "if: steps.route.outputs.checkout_proof == 'true' && "
                         "steps.route.outputs.simulator == 'false'")
        runs = {IOS: (2, dict(plan="SUCCESS", simulator="SKIPPED", build="SKIPPED")),
                WEB: (1, dict(static="SUCCESS", verify="SKIPPED"))}
        plan = dict(name="plan", head_sha=HEAD, run_id=2, conclusion="success",
                    steps=[dict(name=label, conclusion="success")])
        docs = ("M", "ios/MilesWriteUITests/AGENTS.md")
        for diff in [[docs, ("M", "ios/ci/failure_summary.py")], [("M", "ios/ci/offline_gate.py")],
                     [("M", "ios/MilesWrite/Canvas/AGENTS.md")]]:
            with self.subTest(diff=diff), patch.object(m, "api", return_value=dict(total_count=1, jobs=[plan])):
                self.assertTrue(m.coverage(diff, None, runs, pr()))
                self.assertFalse(m.coverage(diff, None, {WEB: runs[WEB]}, pr()))
                self.assertFalse(m.coverage(diff, None, {IOS: runs[IOS]}, pr()))
                self.assertFalse(m.coverage(diff + [("M", "ios/MilesWrite/App/HomeView.swift")], None, runs, pr()))
            for invalid in [dict(plan, run_id=3), dict(plan, head_sha=BASE), dict(plan, steps=[]),
                            dict(plan, steps=[dict(name=label, conclusion="skipped")])]:
                with patch.object(m, "api", return_value=dict(total_count=1, jobs=[invalid])):
                    self.assertFalse(m.coverage(diff, None, runs, pr()))
        guides = {"开发文档与源码入口": (1, dict(guides="SUCCESS"))}
        with patch.object(m, "api", return_value=dict(total_count=1, jobs=[plan])):
            self.assertTrue(m.coverage([docs], None, {IOS: runs[IOS], **guides}, pr()))
            self.assertFalse(m.coverage([docs], None, guides, pr()))
            self.assertFalse(m.coverage([docs], None, {IOS: runs[IOS]}, pr()))
        with patch.object(m, "api", return_value=dict(total_count=1, jobs=[dict(plan, steps=[])])):
            full = {IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS", build="SUCCESS")),
                    WEB: (1, dict(static="SUCCESS", verify="SUCCESS"))}
            self.assertTrue(m.coverage([("M", "ios/ci/offline_gate.py")], None, full, pr()))

    def test_non_simulator_routes_keep_device_and_web_jobs(self):
        runs = {IOS: (2, dict(plan="SUCCESS", simulator="SKIPPED")),
                WEB: (1, dict(static="SUCCESS", verify="SKIPPED"))}
        mixed = [("M", ".github/workflows/ios.yml"), ("M", "tools/ci/unsigned_manifest.py")]
        self.assertTrue(m.coverage(mixed, None, runs, pr()))
        self.assertFalse(m.coverage(mixed, m.RUNS + "8", runs, pr()))
        self.assertFalse(m.coverage(mixed, None, {IOS: runs[IOS]}, pr()))
        self.assertFalse(m.coverage(mixed, None, {WEB: runs[WEB]}, pr()))
        device = mixed + [("M", "ios/ci/device_inputs.py")]
        self.assertFalse(m.coverage(device, None, runs, pr()))
        runs[IOS][1]["build"] = "SUCCESS"
        self.assertTrue(m.coverage(device, None, runs, pr()))
        for extra in ("server/access.mjs", "ios/MilesWrite/Assets.xcassets/icon.png", "ios/ci/icons.mjs"):
            with self.subTest(extra=extra):
                diff = device + [("M", extra)]
                self.assertFalse(m.coverage(diff, None, runs, pr()))
                verified = {**runs, WEB: (1, dict(static="SUCCESS", verify="SUCCESS"))}
                self.assertTrue(m.coverage(diff, None, verified, pr()))
                self.assertFalse(m.coverage(diff + [("M", "shared/tutor-prompts.json")], None, verified, pr()))

    def test_packaging_script_requires_device_build_before_merge(self):
        diff = [("M", "ios/ci/package.sh")]
        web = {WEB: (1, dict(static="SUCCESS", verify="SKIPPED"))}
        for device_job in ("build", "verify-device"):
            ios = {IOS: (2, dict(plan="SUCCESS", **{device_job: "SUCCESS"}))}
            with self.subTest(device_job=device_job):
                self.assertTrue(m.coverage(diff, None, {**web, **ios}, pr()))
        self.assertFalse(m.coverage(diff, None, {**web, IOS: (2, dict(plan="SUCCESS"))}, pr()))
        self.assertFalse(m.coverage(diff, None, {**web, IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS"))}, pr()))
        self.assertFalse(m.coverage(diff, None, {IOS: (2, dict(plan="SUCCESS", build="SUCCESS"))}, pr()))

    def test_default_test_targets_require_static_checks_and_both_native_jobs(self):
        for path in m.pr_scope.TEST_TARGET_FILES:
            diff = [("M", path)]
            jobs = {WEB: (1, dict(static="SUCCESS")),
                    IOS: (2, dict(plan="SUCCESS", simulator="SUCCESS", build="SUCCESS"))}
            self.assertTrue(m.coverage(diff, None, jobs, pr()))
            for workflow, (run, checks) in jobs.items():
                for job in checks:
                    with self.subTest(path=path, missing=job):
                        skipped = {**jobs, workflow: (run, {**checks, job: "SKIPPED"})}
                        self.assertFalse(m.coverage(diff, None, skipped, pr()))

    def test_order_and_actual_verdict(self):
        rows = {1: pr(check("plan", IOS), check("enqueue", IOS), status(m.BATCH))}
        ready = {1: m.green(rows[1])}
        q = queue()
        self.assertIsNone(m.choose(q, BASE, rows, ready, START + 301))
        q["batch"] = dict(state="awaiting_merge", run=8, order=[1], integrated=0, next_pr=1,
                          members=[dict(pr=1, head=HEAD, solo=False)], expected_tree=TREE, trees=[TREE],
                          result=dict(passed=[1]))
        q["next"] = dict(pr=1, head=HEAD, tree=TREE, action="confirm_authorization", preview_source="github")
        self.assertEqual(m.choose(q, BASE, rows, ready, START + 301), (1, TREE))
        second = "e" * 40
        rows[2] = dict(pr(check("plan", IOS), check("enqueue", IOS), status(m.BATCH)), number=2, headRefOid=second)
        rows[2]["commits"]["nodes"][0]["commit"]["oid"] = second
        q["batch"]["members"].append(dict(pr=2, head=second, solo=False))
        q["batch"]["trees"].append("f" * 40)
        q["batch"]["order"] = q["batch"]["result"]["passed"] = [1, 2]
        self.assertEqual(m.choose(q, BASE, rows, ready, START + 301), (1, TREE))
        rows[2]["labels"] = dict(nodes=[dict(name="ios-solo")], pageInfo=dict(hasNextPage=False))
        self.assertIsNone(m.choose(q, BASE, rows, ready, START + 301))
        rows[2]["labels"] = dict(nodes=[], pageInfo=dict(hasNextPage=False))
        q["batch"]["result"]["passed"] = [2]
        self.assertIsNone(m.choose(q, BASE, rows, ready, START + 301))

    def test_single_pass_keeps_delay_and_rechecks_queue_and_activity(self):
        original = pr(check())
        for age, state, final in [(299, "completed", original), (301, "testing", original),
                                  (301, "completed", dict(original, updatedAt="2026-12-20T12:04:55Z")),
                                  (301, "completed", dict(original, headRefOid=TREE)),
                                  (301, "completed", dict(original, title="【单独验证】修正按钮")),
                                  (301, "completed", original)]:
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


class CoordinatorTests(unittest.TestCase):
    def test_only_own_pending_gate_is_excluded_from_quiet_clock(self):
        gate = dict(status(m.GATE), creator=dict(login=m.OWNER), state="PENDING",
                    description="等待", createdAt="2026-12-20T13:00:00Z")
        item = dict(pr(check(), gate), mergeStateStatus="BLOCKED")
        item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"] = "PENDING"
        self.assertEqual(m.green(item, preparing=True)[0], START)
        self.assertIsNone(m.green(item))
        self.assertIsNone(m.green(pr(check(), gate, dict(status(m.BATCH), state="PENDING")), preparing=True))
        self.assertIsNone(m.green(pr(check(), dict(gate, creator=dict(login="outsider"))), preparing=True))
        self.assertIsNone(m.green(pr(check(), check(m.GATE)), preparing=True))
        self.assertTrue(m.need_guides([("M", "changes/development/a.md")]))
        self.assertTrue(m.need_guides([("M", "ios/MilesWrite/Desk.swift")]))
        self.assertFalse(m.need_guides([("M", "ios/ci/mac_slots.py")]))

    def test_delay_is_bounded_and_invalidated_by_candidate_change(self):
        import tempfile
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "snapshot.json"
            now = START
            for seconds in [60, 120, 300, 600, 600]:
                delay = m.InspectionDelay(path, "same")
                self.assertFalse(delay.waiting(now))
                with patch.object(m.time, "time", return_value=now):
                    delay.defer("no progress")
                self.assertTrue(m.InspectionDelay(path, "same").waiting(now + seconds - 1))
                self.assertFalse(m.InspectionDelay(path, "changed").waiting(now + 1))
                now += seconds
            path.write_text("incomplete")
            self.assertFalse(m.InspectionDelay(path, "same").waiting(now))

    def test_publish_separately_verify_before_merge_and_revoke_on_base_change(self):
        item = dict(pr(check()), mergeStateStatus="BLOCKED")
        q = dict(queue(), observed_at=START, inspection=42)
        with (patch.object(m, "snapshot", return_value=(BASE, {1: item})),
              patch.object(m, "inspect_queue", return_value=q), patch.object(m, "enabled", return_value=True),
              patch.object(m, "files", return_value=[("M", "tools/ci/auto_merge.py")]),
              patch.object(m, "verified_runs", return_value=True), patch.object(m.time, "sleep") as sleep,
              patch.object(m.time, "time", return_value=START+1), patch.object(m, "Path") as path,
              patch.object(m, "publish_status") as publish, patch.object(m, "api") as api):
            path.return_value.exists.return_value = False
            m.main(publish=True, observe=True)
            publish.assert_not_called()
            m.main(publish=True)
            msg = m.gate_message(1, BASE, TREE, item, m.green(item, preparing=True))
            publish.assert_called_once_with(item, "success", msg, m.RUNS + "42")
            api.assert_not_called()
            gate = dict(status(m.GATE), creator=dict(login=m.OWNER), description=msg, targetUrl=m.RUNS + "42")
            item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"].append(gate)
            item["mergeStateStatus"] = "CLEAN"
            with self.assertRaisesRegex(ValueError, "new inspection"):
                m.main(publish=True)
            api.assert_not_called()
            q["inspection"] = 43
            item["mergeStateStatus"] = "BLOCKED"
            m.main(publish=True)
            api.assert_not_called()
            item["mergeStateStatus"] = "CLEAN"
            api.side_effect = [dict(merged=True, sha=HEAD), dict(sha=HEAD, tree=dict(sha=TREE), parents=[dict(sha=BASE)])]
            m.main(publish=True)
            self.assertEqual(api.call_args_list[0].args[0], "pulls/1/merge")
            sleep.assert_not_called()
            m.revoke_stale(TREE, {1: item}, {1: m.green(item)})
            self.assertEqual(publish.call_args.args[1], "pending")

    def test_new_activity_during_second_inspection_stops_merge(self):
        item = pr(check())
        msg = m.gate_message(1, BASE, TREE, item, m.green(item))
        gate = dict(status(m.GATE), creator=dict(login=m.OWNER), description=msg, targetUrl=m.RUNS + "42")
        for change in (dict(updatedAt="2026-12-20T12:00:01Z"), dict(reviewDecision="CHANGES_REQUESTED"),
                       dict(isDraft=True), dict(headRefOid=TREE)):
            final = dict(pr(check(), gate), **change)
            with (self.subTest(change=change),
                  patch.object(m, "snapshot", side_effect=[(BASE, {1: pr(check(), gate)}), (BASE, {1: final})]),
                  patch.object(m, "inspect_queue", return_value=dict(queue(), observed_at=START, inspection=43)),
                  patch.object(m, "verify_candidate", return_value=True), patch.object(m, "verified_runs", return_value=True),
                  patch.object(m.time, "time", return_value=START+2), patch.object(m, "Path") as path,
                  patch.object(m, "enabled", return_value=True), patch.object(m, "api") as api):
                path.return_value.exists.return_value = False
                m.main(publish=True)
                api.assert_not_called()

    def batch_gate_fixture(self, preview, *, published=True, source="pinned_merge_tree"):
        # The first member already landed. GitHub can still describe a merge
        # against the old base, while the main workflow has rebuilt the exact
        # next prefix and certified the complete remaining batch.
        rows = {
            1: pr(check("plan", IOS), check("enqueue", IOS), status(m.BATCH)),
            2: dict(pr(check("plan", IOS), check("enqueue", IOS), status(m.BATCH)), number=2, headRefOid="e"*40),
        }
        rows[1]["potentialMergeCommit"] = deepcopy(preview)
        rows[2]["commits"]["nodes"][0]["commit"]["oid"] = rows[2]["headRefOid"]
        rows[2]["mergeStateStatus"] = "BLOCKED"
        item = rows[1]
        item["mergeStateStatus"] = "CLEAN" if published else "BLOCKED"
        order = [10, 1, 2]
        q = dict(queue(), observed_at=START, inspection=43 if published else 42)
        q["batch"] = dict(state="integrating", id="8.1.synthetic", base="0"*40, run=8,
                          order=order, integrated=1, next_pr=1,
                          members=[dict(pr=10, head="1"*40, solo=False),
                                   dict(pr=1, head=HEAD, solo=False),
                                   dict(pr=2, head=rows[2]["headRefOid"], solo=False)],
                          expected_tree=TREE, trees=["2"*40, TREE, "f"*40],
                          result=dict(passed=list(order)))
        q["next"] = dict(pr=1, head=HEAD, tree=TREE, action="confirm_authorization" if published else "review",
                         preview_source=source, preview=None if source == "pinned_merge_tree" else "9"*40)
        ready = {n: m.green(row, preparing=True) for n, row in rows.items()}
        gate = dict(status(m.GATE), creator=dict(login=m.OWNER), targetUrl=m.RUNS + "42",
                    description=m.gate_message(1, BASE, TREE, item, m.gate_evidence(1, q, rows, ready)))
        if not published:
            gate.update(state="PENDING", description="等待")
            item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"] = "PENDING"
        item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"].append(gate)
        return rows, q, gate

    def test_batch_gate_survives_fresh_exact_pinned_or_rest_prefix(self):
        stale = dict(tree=dict(oid="d"*40), parents=dict(totalCount=2,
                     nodes=[dict(oid="0"*40), dict(oid=HEAD)]))
        for preview in (stale, None):
            for source in ("pinned_merge_tree", "github_rest"):
                rows, q, gate = self.batch_gate_fixture(preview, published=False, source=source)
                item = rows[1]
                with (self.subTest(preview=preview, source=source),
                      patch.object(m, "snapshot", side_effect=lambda: (BASE, rows)),
                      patch.object(m, "inspect_queue", return_value=q) as inspect,
                      patch.object(m, "verify_candidate", return_value=True),
                      patch.object(m, "verified_runs", return_value=True),
                      patch.object(m, "enabled", return_value=True),
                      patch.object(m.time, "time", return_value=START+1),
                      patch.object(m, "Path") as path, patch.object(m, "publish_status") as publish,
                      patch.object(m, "api") as api):
                    path.return_value.exists.return_value = False
                    m.main(publish=True)
                    ready = {n: m.green(row, preparing=True) for n, row in rows.items()}
                    message = m.gate_message(1, BASE, TREE, item, m.gate_evidence(1, q, rows, ready))
                    publish.assert_called_once_with(item, "success", message, m.RUNS + "42")
                    api.assert_not_called()

                    # GitHub may still be BLOCKED when the gate first becomes
                    # visible. The new proof can retain it but cannot merge.
                    gate.update(state="SUCCESS", description=message)
                    item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"] = "SUCCESS"
                    q["inspection"] = 43
                    publish.reset_mock()
                    m.main(publish=True)
                    publish.assert_not_called()
                    api.assert_not_called()

                    # A different inspection finally confirms the same prefix
                    # with all checks normal. No self-revocation and one PUT.
                    q["inspection"] = 44
                    q["next"]["action"] = "confirm_authorization"
                    item["mergeStateStatus"] = "CLEAN"
                    api.side_effect = [dict(merged=True, sha="a"*40),
                                       dict(sha="a"*40, tree=dict(sha=TREE), parents=[dict(sha=BASE)])]
                    m.main(publish=True)
                    publish.assert_not_called()
                    self.assertEqual(inspect.call_count, 3)
                    self.assertEqual(api.call_args_list[0].args, ("pulls/1/merge", "-X", "PUT", "-f",
                                                                "sha=" + HEAD, "-f", "merge_method=squash"))
                    self.assertEqual(api.call_count, 2)
                    path.return_value.unlink.assert_called_once()

    def test_batch_gate_requires_fresh_proof_and_unchanged_members(self):
        for case in ("query error", "unavailable plan", "expired query", "wrong main", "wrong next", "wrong tree",
                     "wrong order", "wrong member", "wrong verdict", "wrong source", "other ticket", "other review",
                     "missing check", "missing coverage", "lost run", "changed main", "changed head",
                     "changed activity", "changed labels", "changed title", "changed review",
                     "changed remaining check", "changed remaining review", "same inspection"):
            rows, q, _ = self.batch_gate_fixture(None)
            final = deepcopy(rows)
            final_base = BASE
            if case == "unavailable plan":
                q["batch"] = dict(state="waiting", reason="preview_timeout")
                q["next"] = None
            elif case == "expired query":
                q["observed_at"] -= 121
            elif case == "wrong main":
                q["main"] = "0"*40
            elif case == "wrong next":
                q["next"]["pr"] = 2
            elif case == "wrong tree":
                q["next"]["tree"] = "d"*40
            elif case == "wrong order":
                q["batch"]["order"] = [10, 2, 1]
            elif case == "wrong member":
                q["batch"]["members"][2]["head"] = "d"*40
            elif case == "wrong verdict":
                q["batch"]["result"]["passed"] = [10, 1]
            elif case == "wrong source":
                q["next"]["preview_source"] = "unknown"
            elif case == "other ticket":
                next(c for c in rows[2]["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"]
                     if c.get("context") == m.BATCH)["targetUrl"] = m.RUNS + "9"
            elif case == "other review":
                rows[2]["reviewDecision"] = "CHANGES_REQUESTED"
            elif case == "missing check":
                rows[1]["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"][1]["status"] = "IN_PROGRESS"
            elif case == "changed main":
                final_base = "d"*40
            elif case == "changed head":
                final[1]["headRefOid"] = "d"*40
            elif case == "changed activity":
                final[1]["updatedAt"] = "2026-12-20T12:00:01Z"
            elif case == "changed labels":
                final[1]["labels"]["nodes"] = [dict(name="updated")]
            elif case == "changed title":
                final[1]["title"] = "修改后的标题"
            elif case == "changed review":
                final[1]["reviewDecision"] = "CHANGES_REQUESTED"
            elif case == "changed remaining check":
                c = final[2]["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"][1]
                c["id"] = "new-check-identity"
            elif case == "changed remaining review":
                final[2]["reviewDecision"] = "APPROVED"
            elif case == "same inspection":
                q["inspection"] = 42

            with (self.subTest(case=case),
                  patch.object(m, "snapshot", side_effect=[(BASE, rows), (final_base, final)]),
                  patch.object(m, "inspect_queue", return_value=q,
                               side_effect=ValueError("unavailable queue") if case == "query error" else None),
                  patch.object(m, "verify_candidate", return_value=case != "missing coverage"),
                  patch.object(m, "verified_runs", return_value=case != "lost run"),
                  patch.object(m, "enabled", return_value=True),
                  patch.object(m.time, "time", return_value=START+2),
                  patch.object(m, "Path") as path, patch.object(m, "publish_status") as publish,
                  patch.object(m, "api") as api):
                path.return_value.exists.return_value = False
                if case in ("query error", "same inspection"):
                    with self.assertRaises(ValueError):
                        m.main(publish=True)
                else:
                    m.main(publish=True)
                api.assert_not_called()
                publish.assert_called_once()
                self.assertEqual((publish.call_args.args[0]["number"], publish.call_args.args[1]), (1, "pending"))

    def test_batch_gate_republishes_when_remaining_evidence_or_plan_changes(self):
        for case in ("legacy gate", "member activity", "member review", "member labels", "member title",
                     "member check", "plan identity"):
            rows, q, gate = self.batch_gate_fixture(None)
            if case == "legacy gate":
                gate["description"] = m.gate_message(1, BASE, TREE, rows[1], m.green(rows[1], preparing=True))
            elif case == "member activity":
                rows[2]["updatedAt"] = "2026-12-20T12:00:01Z"
            elif case == "member review":
                rows[2]["reviewDecision"] = "APPROVED"
            elif case == "member labels":
                rows[2]["labels"]["nodes"] = [dict(name="fixed")]
            elif case == "member title":
                rows[2]["title"] = "调整说明"
            elif case == "member check":
                c = rows[2]["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"][1]
                c["completedAt"] = "2026-12-20T12:00:01Z"
            elif case == "plan identity":
                q["batch"]["id"] = "8.1.another-verified-plan"
            old = gate["description"]
            with (self.subTest(case=case),
                  patch.object(m, "snapshot", return_value=(BASE, rows)),
                  patch.object(m, "inspect_queue", return_value=q),
                  patch.object(m, "verify_candidate", return_value=True),
                  patch.object(m, "verified_runs", return_value=True),
                  patch.object(m.time, "time", return_value=START+2),
                  patch.object(m, "Path") as path, patch.object(m, "publish_status") as publish,
                  patch.object(m, "api") as api):
                path.return_value.exists.return_value = False
                m.main(publish=True)
                self.assertEqual([c.args[1] for c in publish.call_args_list], ["pending", "success"])
                self.assertNotEqual(publish.call_args.args[2], old)
                self.assertEqual(publish.call_args.args[3], m.RUNS + "43")
                api.assert_not_called()

    def test_batch_gates_settle_before_final_read_and_uncertain_writes_not_replayed(self):
        for revoke_fails in (False, True):
            rows, q, _ = self.batch_gate_fixture(None)
            item = rows[2]
            extra_gate = dict(status(m.GATE), creator=dict(login=m.OWNER), targetUrl=m.RUNS + "42",
                              description=m.gate_message(2, BASE, "f"*40, item, m.green(item, preparing=True)))
            item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"].append(extra_gate)
            final = deepcopy(rows)
            other = final[2]["commits"]["nodes"][0]["commit"]["statusCheckRollup"]
            other["state"] = "PENDING"
            other["contexts"]["nodes"][-1]["state"] = "PENDING"
            events = []
            snapshots = iter([rows, final])

            def snapshot():
                events.append("read")
                return BASE, next(snapshots)

            def publish(pr, state, message, link):
                events.append((pr["number"], state))
                if revoke_fails and pr["number"] == 2:
                    raise ValueError("uncertain status write")

            with (self.subTest(revoke_fails=revoke_fails),
                  patch.object(m, "snapshot", side_effect=snapshot),
                  patch.object(m, "inspect_queue", return_value=q),
                  patch.object(m, "verify_candidate", return_value=True),
                  patch.object(m, "verified_runs", return_value=True),
                  patch.object(m, "enabled", return_value=True),
                  patch.object(m.time, "time", return_value=START+2), patch.object(m, "Path") as path,
                  patch.object(m, "publish_status", side_effect=publish),
                  patch.object(m, "api", side_effect=[dict(merged=True, sha="a"*40),
                      dict(sha="a"*40, tree=dict(sha=TREE), parents=[dict(sha=BASE)])]) as api):
                path.return_value.exists.return_value = False
                if revoke_fails:
                    with self.assertRaisesRegex(ValueError, "uncertain status write"):
                        m.main(publish=True)
                    self.assertEqual(events, ["read", (2, "pending"), (1, "pending")])
                    api.assert_not_called()
                else:
                    m.main(publish=True)
                    self.assertEqual(events, ["read", (2, "pending"), "read"])
                    self.assertEqual(api.call_args_list[0].args[0], "pulls/1/merge")
                    self.assertEqual(api.call_count, 2)

    def test_batch_gate_checks_despite_backoff_and_observe_cannot_write(self):
        rows, q, _ = self.batch_gate_fixture(None)
        q["batch"] = dict(state="waiting", reason="preview_timeout")
        q["next"] = None
        with (patch.object(m, "snapshot", return_value=(BASE, rows)),
              patch.object(m, "inspect_queue", return_value=q) as inspect,
              patch.object(m, "InspectionDelay") as delay, patch.object(m, "Path") as path,
              patch.object(m.time, "time", return_value=START+2),
              patch.object(m, "publish_status") as publish, patch.object(m, "api") as api):
            path.return_value.exists.return_value = False
            delay.return_value.waiting.return_value = True
            m.main(publish=True, state=Path("synthetic"))
            inspect.assert_called_once_with(BASE)
            self.assertEqual(publish.call_args.args[1], "pending")
            api.assert_not_called()
            publish.reset_mock()
            m.main(publish=True, observe=True)
            publish.assert_not_called()
            api.assert_not_called()

    def test_independent_gate_cannot_use_a_stale_preview_even_when_tree_matches(self):
        item = pr(check())
        gate = dict(status(m.GATE), creator=dict(login=m.OWNER),
                    description=m.gate_message(1, BASE, TREE, item, m.green(item)), targetUrl=m.RUNS + "42")
        item["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"].append(gate)
        item["potentialMergeCommit"]["parents"]["nodes"][0]["oid"] = "d"*40
        with patch.object(m, "publish_status") as publish:
            m.revoke_stale(BASE, {1: item}, {1: m.green(item)})
            self.assertEqual(publish.call_args.args[1], "pending")

    def test_run_provenance_and_base(self):
        repo = dict(id=m.REPO_ID, full_name=m.REPO)
        owner = dict(login=m.OWNER)
        run = dict(id=2, run_attempt=3, actor=owner, triggering_actor=owner, repository=repo, head_repository=repo,
                   path=".github/workflows/checks.yml", event="pull_request", head_sha=HEAD,
                   pull_requests=[dict(number=1, base=dict(ref="main", sha=BASE), head=dict(sha=HEAD))],
                   status="completed", conclusion="success")
        job = dict(name="static", status="completed", conclusion="success", run_id=2, run_attempt=3, head_sha=HEAD)
        runs = {WEB: (2, {"static": "SUCCESS"})}
        with patch.object(m, "api", side_effect=[run, dict(total_count=1, jobs=[job]), run, run]) as api:
            self.assertTrue(m.verified_runs(pr(), runs, BASE))
            self.assertEqual(api.call_args_list[1].args[0], "actions/runs/2/attempts/3/jobs?per_page=100")
            self.assertFalse(m.verified_runs(pr(), runs, TREE))
            self.assertFalse(m.verified_runs(pr(), {IOS: (2, {})}, BASE))
        for edit in (dict(run_attempt=2), dict(head_sha=BASE), dict(conclusion="skipped"), dict(name="verify")):
            with patch.object(m, "api", side_effect=[run, dict(total_count=1, jobs=[dict(job, **edit)])]):
                self.assertFalse(m.verified_runs(pr(), runs, BASE))

    def test_supplementary_diagnosis_never_supplies_formal_jobs(self):
        diagnostic = "iPad focused diagnostics"
        self.assertIsNone(m.green(pr(check("plan", diagnostic))))
        result = m.green(pr(check(), check("plan", diagnostic), check("overlap", diagnostic, "SKIPPED")))
        self.assertEqual(set(result[2]), {WEB})
        self.assertIsNone(m.green(pr(check(), check("plan", diagnostic, "FAILURE"))))

    def test_storage_requires_its_full_active_matrix(self):
        with patch.object(m, "files", return_value=[("M", "tools/ci/mac_storage.py")]), \
                patch.object(m, "verified_runs", return_value=True):
            runs = {WEB: (1, {"static": "SUCCESS"})}
            self.assertFalse(m.verify_candidate(1, BASE, pr(), (START, None, runs)))
            jobs = {"storage (1)": "SUCCESS"}
            runs["原生评审缓存盘点"] = (2, jobs)
            self.assertFalse(m.verify_candidate(1, BASE, pr(), (START, None, runs)))
            jobs["storage (2)"] = "SUCCESS"
            self.assertTrue(m.verify_candidate(1, BASE, pr(), (START, None, runs)))

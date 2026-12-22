"""Deterministic routing, exact coverage, transfer races and early failure."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import native_slot as slot
import offline_gate as gate
import parallel_gate as runner
import ui_priority as priority
import ui_split as split
from test_shards import digest


UNIT = "MilesWriteTests/BoardTests/testSave"
UI = "MilesWriteUITests/WritingTests/testShare"
SETTINGS = split.SETTINGS + "testOpen"
SKIP = "-skip-testing:" + gate.LIVE


def passed(n):
    return dict(result="Passed", passedTests=n, failedTests=0, skippedTests=0,
                totalTestCount=n, expectedFailures=0)


class UIPipeline(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.log = self.root / "test.log"

    def test_diff_and_failure_hints_can_only_reorder_known_selected_ui(self):
        source = """extension WritingTests {
    @MainActor
    func testShare() throws {
        tap()
    }
    func testOther() {
        tap()
    }
}"""
        for diff in ["@@ -0,0 +3,3 @@", "@@ -4 +4 @@", "@@ -5 +4,0 @@"]:
            self.assertEqual(priority.affected("WritingTests", source, diff), {UI})
        self.assertFalse(priority.affected("WritingTests", source, "@@ -1 +1 @@"))
        self.log.write_text("Test Case '-[MilesWriteUITests.WritingTests testShare]' failed (1.2 seconds).\n")
        paths = [self.root / "previous"]
        priority.remember(paths, [self.log])
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(priority.select({UNIT, UI}, paths, print), {UI})
            self.assertFalse(priority.select({UNIT, SETTINGS}, paths, print))
        paths[0].write_text(json.dumps([UNIT, "unknown"]))
        self.assertFalse(priority.select({UNIT, UI}, paths, print))

    def test_prioritized_failure_stops_and_success_executes_complement_once(self):
        def run(status):
            env = dict(GITHUB_EVENT_NAME="pull_request", GITHUB_REF="refs/pull/12/merge", MILES_GATE_HELD="1")
            with patch.dict(os.environ, env, clear=True), patch.object(priority, "ROOT", self.root), \
                    patch.object(priority, "select", return_value={UI}), \
                    patch.object(runner, "inventory", return_value={UNIT, UI, SETTINGS}), \
                    patch.object(runner, "stage", side_effect=[(status, passed(1)), (0, passed(2))]) as stage:
                result = runner.run(self.root, self.root / "Test.xcresult", [SKIP], ["-destination", "one"],
                                    Mock(), Mock())
                self.assertEqual(result, status)
                calls = [call.args for call in stage.call_args_list]
                self.assertEqual(calls[0][4], runner.only({UI}))
                return calls
        self.assertEqual(len(run(65)), 1)
        self.assertFalse((self.root / "summary.json").exists())
        first, rest = run(0)
        self.assertEqual(first[2], rest[2])
        self.assertNotEqual(first[1], rest[1])
        self.assertIn("-skip-testing:" + UI, rest[4])
        self.assertEqual(rest[5], {UNIT, SETTINGS})
        self.assertEqual(json.loads((self.root / "summary.json").read_text()), passed(3))

    def test_missing_duplicate_or_bad_part_cannot_pass(self):
        for part in [({UI}, passed(1)), (set(), passed(0)), ({UNIT}, passed(2)),
                     ({UNIT}, dict(passed(1), failedTests=1))]:
            with self.assertRaises(ValueError):
                runner.combine([({UI}, passed(1)), part], {UI, UNIT})

    def test_stop_offering_only_after_same_attempt_listener_and_skipped_peer(self):
        env = dict(GITHUB_RUN_ID="21", GITHUB_RUN_ATTEMPT="2", PR_HEAD_SHA="a" * 40)
        ready = dict(name="ui-ready", run_id=21, run_attempt=2, head_sha=env["PR_HEAD_SHA"],
                     status="completed", conclusion="success")
        peer = dict(ready, name="ui-peer", conclusion="skipped")
        with patch.dict(os.environ, env), patch.object(split, "report"), \
                patch.object(split.subprocess, "check_output") as query:
            query.return_value = json.dumps(dict(total_count=2, jobs=[ready, peer]))
            self.assertTrue(split.listener_ended())
            endpoint = f"repos/{gate.REPO}/actions/runs/21/attempts/2/jobs?per_page=100"
            query.assert_called_once_with(["gh", "api", endpoint], timeout=8)
            for jobs in ([ready], [ready, ready, peer], [dict(ready, run_id=22), peer],
                         [dict(ready, run_attempt=1), peer], [ready, dict(peer, head_sha="b" * 40)],
                         [dict(ready, conclusion="failure"), peer], [dict(ready, status="in_progress"), peer],
                         [ready, dict(peer, conclusion="success")], [ready, dict(peer, status="queued")]):
                query.return_value = json.dumps(dict(total_count=len(jobs), jobs=jobs))
                self.assertFalse(split.listener_ended())
            query.side_effect = [json.dumps(dict(total_count=3, jobs=[ready, peer])), "{", OSError()]
            for _ in range(3):
                self.assertFalse(split.listener_ended())

    def test_ended_listener_preserves_priority_and_runs_all_remaining_cases_together(self):
        cases = {UI, UNIT, SETTINGS, priority.SHELF}
        env = dict(MILES_UI_SPLIT="true", MILES_UI_LISTENER_ENDED="true")
        with patch.dict(os.environ, env, clear=True), patch.object(split, "exchange") as exchange, \
                patch.object(priority, "indexes", return_value=[self.root / "previous"]), \
                patch.object(priority, "select", return_value={UI}), \
                patch.object(runner, "inventory", return_value=cases), \
                patch.object(runner, "stage", side_effect=[(0, passed(1)), (0, passed(3))]) as stage:
            self.assertEqual(runner.run(self.root, self.root / "Test.xcresult", [SKIP], [], Mock(), Mock()), 0)
            exchange.assert_not_called()
            first, rest = stage.call_args_list
            self.assertEqual(first.args[5], {UI})
            self.assertEqual(rest.args[5], cases - {UI})
            self.assertEqual(rest.args[4], [SKIP, "-skip-testing:" + UI])
            self.assertEqual(json.loads((self.root / "summary.json").read_text()), passed(4))

    def test_peer_probe_does_not_claim_the_offer_or_follow_indirect_paths(self):
        alias = self.root / "alias"
        alias.symlink_to(self.root, target_is_directory=True)
        with patch.object(split, "exchange", return_value=alias), self.assertRaises(ValueError):
            split.peer_expired()
        with patch.object(split, "exchange", return_value=self.root), patch.object(split, "report"):
            split.atomic(self.root / "offer.json", {})
            self.assertFalse(split.peer_expired())
            self.assertTrue(split.take(self.root, "local"))
            self.assertTrue(split.peer_expired())
            (self.root / "offer.json").symlink_to(self.root / "local.json")
            with self.assertRaises(ValueError):
                split.peer_expired()
            (self.root / "offer.json").unlink()
            split.atomic(self.root / "offer.json", {"claim_until": 0})
            self.assertTrue(split.peer_expired())
            self.assertTrue((self.root / "offer.json").is_file())

    def test_paper_tap_does_not_start_an_isolated_cold_shard(self):
        cases = gate.inventory()
        peer = split.peer_cases(cases)
        self.assertIn(priority.PAPER_TEXT, cases - peer)
        self.assertIn(priority.SHELF, cases - peer)
        self.assertTrue(peer and all(c.startswith(split.SETTINGS) for c in peer))
        with patch.dict(os.environ, {}, clear=True), patch.object(priority, "previous", return_value={priority.PAPER_TEXT}):
            first = priority.select(cases, [], print)
            self.assertEqual(first, {priority.SHELF, priority.PAPER_TEXT})
            self.assertFalse(first & split.peer_cases(cases - first))
            self.assertEqual(priority.select({priority.PAPER_TEXT}, [], print), {priority.PAPER_TEXT})

    def test_timing_hints_balance_only_eligible_cases_and_expire_before_claim(self):
        times = self.root / "review/Xcode-27C47"
        times.mkdir(parents=True)
        path = times / "ui-seconds.json"
        slow = split.SETTINGS + "testSlow"
        cases = {UI, SETTINGS, slow, priority.PAPER_TEXT}
        with patch.dict(os.environ, MILES_PACKAGE_CACHE_PATH=str(times / "packages")):
            for raw in ("{", "[]", '{"unknown": [2]}', '{"unknown": [1e200]}'):
                path.write_text(raw)
                self.assertEqual(split.schedule(cases, print), ({SETTINGS, slow}, None))
            path.write_text(json.dumps({UI: [50], SETTINGS: [50], slow: [98, 100, 500],
                                        priority.PAPER_TEXT: [50]}))
            selected, window = split.schedule(cases, print)
            self.assertEqual(selected, {slow})
            self.assertEqual(window, 90)
            self.assertEqual(split.schedule({slow}, print), (set(), None))
            split.atomic(self.root / "offer.json", {"claim_until": 100})
            with patch.object(split.time, "monotonic", return_value=101):
                self.assertTrue(split.expired(self.root))
            self.assertTrue(split.take(self.root, "local"))

    def test_time_samples_are_bounded_and_only_from_selected_passes(self):
        times = self.root / "review/Xcode-27C47"
        times.mkdir(parents=True)
        path = times / "ui-seconds.json"
        self.log.write_text("Test Case '-[MilesWriteUITests.WritingTests testShare]' passed (2.51 seconds).\n"
                            "Test Case '-[MilesWriteUITests.WritingTests testOther]' passed (3.0 seconds).\n")
        remote = ["Test Case '-[MilesWriteUITests.SettingsNavigationTests testOpen]' passed (11.5 seconds)."]
        with patch.dict(os.environ, MILES_PACKAGE_CACHE_PATH=str(times / "packages")):
            for _ in range(6):
                split.record_times([self.log], remote, {UI, SETTINGS}, print)
        self.assertEqual(json.loads(path.read_text()), {UI: [2.51] * 5, SETTINGS: [11.5] * 5})

    def test_handoff_survives_either_owner_finishing_first(self):
        path = self.root / "attempt"
        with patch.object(split, "exchange", return_value=path), patch.object(split, "clone"), \
                patch.object(split, "identity", return_value={}), patch.object(split, "product_digest", return_value="ok"):
            with split.offer(self.root, {SETTINGS}, print):
                self.assertTrue(split.take(path, "peer"))
            # Primary failed. The peer must still be able to publish its result.
            split.atomic(path / "done.json", {"status": 0})
            split.leave_exchange(path)
            self.assertFalse(path.exists())
            with split.offer(self.root, {SETTINGS}, print) as ticket:
                self.assertTrue(split.take(path, "peer"))
                split.atomic(path / "done.json", {"source": digest(ticket[1]), "status": 1})
                split.leave_exchange(path)
                with self.assertRaisesRegex(ValueError, "peer failed"):
                    split.check_peer(ticket)
            self.assertFalse(path.exists())
            with split.offer(self.root, {SETTINGS}, print):
                pass
            self.assertFalse(path.exists())

    def test_only_one_side_can_own_settings(self):
        split.atomic(self.root / "offer.json", {})
        self.assertIsNone(split.collect((self.root, {}), {SETTINGS}, self.log, print))
        self.assertFalse(split.take(self.root, "peer"))

    def listen(self, statuses, publish_at=None):
        elapsed = 0
        replies = Mock(side_effect=statuses)

        def advance(seconds):
            nonlocal elapsed
            elapsed += seconds

        def query(args, **kwargs):
            self.assertEqual(args[2], f"repos/{gate.REPO}/actions/runs/21/attempts/2/jobs")
            if elapsed == publish_at:
                split.atomic(self.root / "offer.json", {"claim_until": elapsed + 10})
            return replies()

        env = dict(GITHUB_RUN_ID="21", GITHUB_RUN_ATTEMPT="2", GITHUB_OUTPUT=str(self.log))
        with patch.dict(os.environ, env), patch.object(split, "exchange", return_value=self.root), \
                patch.object(split, "report"), patch.object(split, "time") as clock, \
                patch.object(split.subprocess, "check_output", query):
            clock.monotonic.side_effect = lambda: elapsed
            clock.sleep.side_effect = advance
            with patch.object(split, "ROOT", self.root):
                split.wait_for_offer()
        return elapsed

    def test_queued_primary_yields_listener_and_keeps_unclaimed_methods(self):
        self.assertEqual(self.listen(["queued", "pending", "waiting", "queued"]), 60)
        self.assertFalse(self.log.exists())
        split.atomic(self.root / "offer.json", {})
        self.assertIsNone(split.collect((self.root, {}), {SETTINGS}, self.log, print))
        self.assertFalse(split.take(self.root, "peer"))

    def test_missing_or_ambiguous_status_resets_queue_timer(self):
        for unknown in ("", "queued\npending", OSError()):
            with self.subTest(unknown=unknown):
                self.assertEqual(self.listen(["queued"] * 3 + [unknown] + ["queued"] * 4), 140)
                self.assertFalse(self.log.exists())

    def test_running_primary_keeps_listener_until_completion_or_timeout(self):
        self.assertEqual(self.listen(["queued"] * 3 + ["in_progress"] + ["pending"] * 4 + ["completed"]), 160)
        self.assertEqual(self.listen(["in_progress"] * 75), 25 * 60)
        self.assertFalse(self.log.exists())

    def test_running_primary_publishes_offer_after_queue_grace(self):
        self.assertEqual(self.listen(["queued"] * 2 + ["in_progress"] * 3, publish_at=80), 82)
        self.assertEqual(self.log.read_text(), "available=true\n")

    def test_local_offer_takes_precedence_over_delayed_queue_status(self):
        self.assertEqual(self.listen(["queued"] * 4, publish_at=60), 60)
        self.assertEqual(self.log.read_text(), "available=true\n")
        self.assertTrue((self.root / "offer.json").is_file())

    def test_busy_offer_expires_without_scheduling_an_empty_peer(self):
        split.atomic(self.root / "offer.json", {"claim_until": 4})
        with slot.lock_file(self.root, "admission") as held:
            self.assertTrue(slot.take(held))
            self.assertEqual(self.listen([]), 4)
            self.assertFalse(self.log.exists())
            self.assertTrue(slot.admission_busy(self.root))
        self.assertFalse(slot.admission_busy(self.root))
        self.assertTrue(split.take(self.root, "local"))

    def test_slot_clears_while_offer_is_still_open(self):
        split.atomic(self.root / "offer.json", {"claim_until": 10})
        with patch.object(split, "admission_busy", side_effect=[True, True, False]):
            self.assertEqual(self.listen([]), 4)
        self.assertEqual(self.log.read_text(), "available=true\n")
        self.assertTrue(split.take(self.root, "peer"))

    def test_withdrawal_during_slot_probe_does_not_schedule_a_peer(self):
        offer = self.root / "offer.json"
        split.atomic(offer, {})
        for busy in (False, True):
            def withdraw(_root):
                offer.rename(self.root / "local.json")
                return busy
            with patch.object(split, "admission_busy", side_effect=withdraw):
                self.assertEqual(self.listen([]), 2 if busy else 0)
            self.assertFalse(self.log.exists())
            (self.root / "local.json").rename(offer)

    def test_probe_never_creates_or_follows_an_admission_file(self):
        link = self.root / "admission"
        self.assertFalse(slot.admission_busy(self.root))
        self.assertFalse(link.exists())
        with slot.lock_file(self.root, "other") as held:
            self.assertTrue(slot.take(held))
            link.symlink_to(self.root / "other")
            self.assertFalse(slot.admission_busy(self.root))

    def test_expired_offer_cannot_start_peer(self):
        split.atomic(self.root / "offer.json", {"claim_until": 0})
        self.assertEqual(self.listen([]), 0)
        self.assertFalse(self.log.exists())

    def test_peer_is_bound_to_exact_attempt_selection_and_recorded_xctest(self):
        manifest = dict(identity="same", methods=[SETTINGS])
        ticket = (self.root, manifest)
        split.atomic(self.root / "offer.json", manifest)
        self.assertTrue(split.take(self.root, "peer"))
        self.assertFalse(split.take(self.root, "local"))
        self.log.write_text("Test Suite 'MilesWriteUITests.xctest' started at 2026-12-20 01:00:00.000.\n"
                            "Test Suite 'MilesWriteUITests.xctest' passed at 2026-12-20 01:02:00.000.\n")
        case = "Test Case '-[MilesWriteUITests.SettingsNavigationTests testOpen]' passed (30.0 seconds)."
        record = dict(source=digest(manifest), status=0, summary=passed(1), cases=[case],
                      interval=["2026-12-20T01:01:30", "2026-12-20T01:02:30"])
        report = Mock()
        split.check_peer(ticket)
        split.atomic(self.root / "done.json", dict(record, status=1))
        with self.assertRaises(ValueError):
            split.check_peer(ticket)
        for bad in [dict(status=65), dict(source="another"), dict(cases=[]), dict(cases=[case, case]),
                    dict(cases=[case.replace("testOpen", "testOld")]), dict(summary=passed(0))]:
            split.atomic(self.root / "done.json", dict(record, **bad))
            with self.assertRaises(ValueError):
                split.collect(ticket, {SETTINGS}, self.log, report)
        split.atomic(self.root / "done.json", record)
        self.assertEqual(split.collect(ticket, {SETTINGS}, self.log, report), passed(1))
        self.assertIn("30.00", report.call_args.args[0])

    def test_runner_temp_alias_is_canonicalized_without_allowing_escape(self):
        scratch = self.root / "real"
        scratch.mkdir()
        alias = self.root / "alias"
        alias.symlink_to(scratch, target_is_directory=True)
        (scratch / "job").mkdir()
        (scratch / "escape").symlink_to(self.root, target_is_directory=True)
        with patch.object(split, "ROOT", self.root / "Slots"), patch.dict(os.environ, RUNNER_TEMP=str(alias)):
            self.assertEqual(split.scratch_products(alias / "job"), scratch / "job/Products")
            with self.assertRaises(ValueError):
                split.scratch_products(alias / "escape")

    def test_attempt_and_repository_separation(self):
        env = dict(GITHUB_REPOSITORY=gate.REPO, GITHUB_REPOSITORY_ID=str(gate.REPO_ID),
                   GITHUB_WORKFLOW_REF=gate.REPO + "/.github/workflows/ios.yml@refs/pull/12/merge",
                   GITHUB_EVENT_NAME="pull_request", GITHUB_RUN_ID="21", GITHUB_RUN_ATTEMPT="1",
                   MILES_UI_SPLIT="true", MILES_SIM_POOL="true", GITHUB_SHA="1" * 40)
        with patch.dict(os.environ, env):
            original = split.exchange()
            with patch.dict(os.environ, GITHUB_RUN_ATTEMPT="2"):
                self.assertNotEqual(original, split.exchange())
            for k in ("GITHUB_REPOSITORY_ID", "GITHUB_WORKFLOW_REF", "GITHUB_EVENT_NAME", "GITHUB_SHA"):
                with patch.dict(os.environ, {k: "other"}), self.assertRaises(ValueError):
                    split.exchange()

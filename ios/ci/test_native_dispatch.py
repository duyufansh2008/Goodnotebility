import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import native_slot as slot


class DispatchTests(unittest.TestCase):
    def test_lanes_are_attempt_specific_and_ignore_own_device_job(self):
        runs = [dict(id=n, run_attempt=3, path=".github/workflows/ios.yml") for n in (5, 6)]

        def api(args, **kwargs):
            self.assertTrue(0 < kwargs["timeout"] <= 12)
            if "?status=" in args[2]:
                return json.dumps(dict(total_count=2, workflow_runs=runs))
            self.assertIn("/6/attempts/3/jobs?", args[2])
            return json.dumps(dict(total_count=2, jobs=[
                dict(labels=[label], status="queued"),
                dict(labels=["miles-simulator"], status="completed")]))

        for label, expected in [("miles-ci", {1}), ("miles-sim-1", {1}), ("miles-sim-2", {2}),
                                ("miles-simulator", {1, 2}), ("miles-light", set())]:
            with patch.dict(os.environ, GITHUB_REPOSITORY="org/repo", GITHUB_RUN_ID="5"), \
                    patch.object(slot.subprocess, "check_output", side_effect=api) as probe:
                self.assertEqual(slot.active_lanes(), expected)
                self.assertEqual(probe.call_count, 5)

    def test_truncated_queue_never_justifies_pinning_or_dispatch(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "result"
            with patch.dict(os.environ, GITHUB_REPOSITORY="org/repo", GITHUB_RUN_ID="5", GITHUB_OUTPUT=str(out)), \
                    patch.object(slot.subprocess, "check_output", return_value='{"total_count":1,"workflow_runs":[]}'), \
                    patch.object(slot, "report"):
                slot.dispatch_hint(False)
                slot.dispatch_hint(True)
            self.assertEqual(out.read_text(), "prefer_second=false\navailable=false\n")

    def test_claim_requires_time_and_free_lock(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(slot.time, "monotonic", return_value=10), \
                patch("ui_split.exchange", return_value=Path(directory).resolve()), \
                patch.object(slot, "admission_busy", return_value=False) as busy:
            offer = Path(directory) / "offer.json"
            for until, expected in [(None, False), (35, False), (41, True)]:
                offer.write_text(json.dumps(dict(claim_until=until)))
                self.assertEqual(slot.can_handoff(), expected)
            busy.return_value = True
            self.assertFalse(slot.can_handoff())

    def test_recheck_lanes_before_allowing_a_peer(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "result"
            with patch.dict(os.environ, GITHUB_OUTPUT=str(out)), patch.object(slot, "report"), \
                    patch.object(slot, "can_handoff", return_value=True), \
                    patch.object(slot, "active_lanes", side_effect=[{1}, {2}, {1}, {2}, TimeoutError]):
                for peer in (False, False, True, True, True):
                    slot.dispatch_hint(peer)
            self.assertEqual(out.read_text().splitlines(), [
                "prefer_second=true", "prefer_second=false", "available=false", "available=true", "available=false"])

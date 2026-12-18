"""Offline negative cases for the pilot adapter; never invokes Xcode or a device."""
import copy
import json
import os
from contextlib import ExitStack
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import split_pilot as pilot

BASE = {"mode": "full", "matrix": {"include": [{"id": "core"}, {"id": "ui"}]},
        "shards": {"core": {"only": ["MilesWriteTests/BoardTests"], "skip": []},
                   "ui": {"only": ["MilesWriteUITests"], "skip": []}}}
WORKFLOW = Path(__file__).resolve().parents[2] / ".github/workflows/ios-split-pilot.yml"


class PilotTests(unittest.TestCase):
    def test_plan_must_be_bounded_full_and_unique(self):
        self.assertEqual(pilot.matrix(BASE), BASE["matrix"])
        for rows in ([], [{"id": "core"}] * 2, [{"id": "unknown"}], [{"id": "core", "os": "elsewhere"}]):
            p = copy.deepcopy(BASE)
            p["matrix"]["include"] = rows
            with self.assertRaises(ValueError):
                pilot.matrix(p)
        for key, value in (("mode", "changed"), ("shards", {})):
            with self.assertRaises(ValueError):
                pilot.matrix(dict(BASE, **{key: value}))

    def test_filters_are_argv_and_never_empty(self):
        self.assertEqual(pilot.helpers(BASE, "ui"), ["--only", "MilesWriteUITests"])
        with self.assertRaises(ValueError):
            pilot.helpers(BASE, "absent")
        for selectors in ([], ["other"], ["MilesWriteTests/Foo; baz"]):
            p = copy.deepcopy(BASE)
            p["shards"]["core"]["only"] = selectors
            with self.assertRaises(ValueError):
                pilot.helpers(p, "core")

    def test_integration_uses_only_exclusions_and_never_reenables_live_ocr(self):
        live = "MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"
        other = "MilesWriteTests/PencilTests"
        plan = {"mode": "full", "matrix": {"include": [{"id": "integration"}]},
                "shards": {"integration": {"only": ["MilesWriteTests"], "skip": [live, other]}}}
        self.assertEqual(pilot.helpers(plan, "integration"),
                         ["--skip", "MilesWriteUITests", "--skip", live, "--skip", other])
        for missing_or_wrong in ([other], [live, "MilesWriteUITests/HomeTests"]):
            altered = copy.deepcopy(plan)
            altered["shards"]["integration"]["skip"] = missing_or_wrong
            with self.assertRaises(ValueError):
                pilot.helpers(altered, "integration")

    @patch.dict(os.environ, {"GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "2"})
    def test_missing_extra_wrong_attempt_and_duplicate_artifact_never_pass(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "received"
            source.mkdir()
            for state in ("missing", "complete", "duplicate", "extra", "stale"):
                if state in ("missing", "complete"):
                    shard = "core" if state == "missing" else "ui"
                    d = source / (pilot.prefix() + shard)
                    d.mkdir()
                    (d / (shard + ".json")).write_text("{}")
                elif state == "duplicate":
                    (d / "core.json").write_text("{}")
                elif state == "extra":
                    (d / "core.json").unlink()
                    (source / "unknown").mkdir()
                elif state == "stale":
                    (source / "unknown").rmdir()
                    d.rename(source / "split-receipt-123-1-ui")
                if state == "complete":
                    pilot.collect(BASE, source, root / "proof")
                    self.assertEqual(sorted(p.name for p in (root / "proof").iterdir()), ["core.json", "ui.json"])
                else:
                    with self.assertRaises(ValueError):
                        pilot.collect(BASE, source, root / "bad")

    def test_runtime_matches_sdk_and_ipad_without_reusing_udid(self):
        key = "com.apple.CoreSimulator.SimRuntime.iOS-27-1"
        kind = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro"
        runtimes = {"runtimes": [{"identifier": key, "isAvailable": True, "version": "27.1.1", "buildversion": "TEST"}]}
        devices = {"devices": {key: [{"deviceTypeIdentifier": kind, "isAvailable": True, "udid": "existing"}]}}
        self.assertEqual(pilot.select_simulator(devices, runtimes, "27.1"), {"runtime": key, "build": "TEST", "type": kind})
        for bad, sdk in ((devices, "26.1"), ({"devices": {}}, "27.1")):
            with self.assertRaises(ValueError):
                pilot.select_simulator(bad, runtimes, sdk)

    @patch.dict(os.environ, {"GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "1"})
    def test_full_receipt_pipeline_with_synthetic_xctest_output(self):
        """Actual planner, receipt, collection and verdict, but NO Xcode/simulator."""
        base = ["python3", str(pilot.CI / "test_shards.py")]
        plan = json.loads(subprocess.check_output([*base, "plan", "--mode", "full"]))
        sdk = "27.1"
        rt = "com.apple.CoreSimulator.SimRuntime.iOS-27-1"
        kind = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro"
        sims = {"devices": {rt: [{"deviceTypeIdentifier": kind, "isAvailable": True}]}}
        runtimes = {"runtimes": [{"identifier": rt, "isAvailable": True, "version": sdk, "buildversion": "T"}]}
        spec = pilot.select_simulator(sims, runtimes, sdk)
        actual_run = subprocess.run
        with tempfile.TemporaryDirectory() as temp, ExitStack() as mocks:
            root = Path(temp)
            source = root / "downloaded"
            source.mkdir()
            mocks.enter_context(patch.object(pilot, "all_devices", return_value=sims))
            mocks.enter_context(patch.object(pilot, "runtime_inventory", return_value=runtimes))
            mocks.enter_context(patch.object(pilot, "sdk_version", return_value=sdk))
            mocks.enter_context(patch.dict(os.environ, SIM_SPEC=json.dumps(spec), GITHUB_SHA=plan["commit"],
                                           PRODUCT_SHA256="1" * 64))
            for shard, part in plan["shards"].items():
                scratch = root / shard
                scratch.mkdir()
                (scratch / "plan.json").write_text(json.dumps(plan))
                simulated = []

                def fake(command, **kwargs):
                    if "sim_products.py" in " ".join(command):
                        self.assertEqual(command[2:5], ["test", "--sha", plan["commit"]])
                        self.assertEqual(command[command.index("--digest") + 1], "1" * 64)
                        self.assertEqual(command[command.index("--result") + 2:], pilot.helpers(plan, shard))
                        for case in part["expected"]:
                            bundle, klass, method = case.split("/")
                            kwargs["stdout"].write(f"Test Case '-[{bundle}.{klass} {method}]' passed (0.1 seconds).\n")
                        simulated.append("test")
                    elif command[:4] == ["xcrun", "xcresulttool", "get", "test-results"]:
                        json.dump(dict(result="Passed", failedTests=0, skippedTests=0,
                                       passedTests=len(part["expected"])), kwargs["stdout"])
                        simulated.append("summary")
                    else:
                        return actual_run(command, **kwargs)
                    return subprocess.CompletedProcess(command, 0)

                with patch.dict(os.environ, SHARD=shard), patch.object(subprocess, "run", side_effect=fake), \
                        patch.object(subprocess, "check_output", return_value="01234567-1234-1234-1234-0123456789AB"):
                    pilot.run(scratch)
                self.assertEqual(simulated, ["test", "summary"])
                with patch.object(subprocess, "run") as cleanup_call:
                    pilot.cleanup(scratch)
                    self.assertEqual([c.args[0][2] for c in cleanup_call.call_args_list], ["shutdown", "delete"])
                    self.assertEqual({c.args[0][3] for c in cleanup_call.call_args_list},
                                     {"01234567-1234-1234-1234-0123456789ab"})
                    self.assertFalse((scratch / "owned-device").exists())
                (scratch / "receipts").rename(source / (pilot.prefix() + shard))
            pilot.collect(plan, source, root / "checked")
            (root / "plan.json").write_text(json.dumps(plan))
            verified = json.loads(subprocess.check_output([*base, "verify", "--plan", root / "plan.json",
                                                          "--receipts", root / "checked"]))
            self.assertEqual(verified["distinctPasses"], sum(len(p["expected"]) for p in plan["shards"].values()))

    def test_real_workflow_guard_and_gate(self):
        text = WORKFLOW.read_text()
        guard = next(line.strip() for line in text.splitlines() if '[[ "$GITHUB_EVENT_NAME"' in line)
        grep = next(line.strip() for line in text.splitlines() if line.strip().startswith("jq -e 'keys =="))
        for event, repo, ref, ok in (
            ("workflow_dispatch", "duyufansh2008/Goodnotebility", "refs/heads/main", True),
            ("workflow_dispatch", "other/fork", "refs/heads/main", False),
            ("pull_request", "duyufansh2008/Goodnotebility", "refs/heads/main", False),
            ("workflow_dispatch", "duyufansh2008/Goodnotebility", "refs/heads/topic", False),
            ("push", "duyufansh2008/Goodnotebility", "refs/tags/ios-v1", False)):
            env = dict(os.environ, GITHUB_EVENT_NAME=event, GITHUB_REPOSITORY=repo, GITHUB_REF=ref)
            self.assertIs(subprocess.run(["bash", "-c", guard], env=env).returncode == 0, ok)
        for state in ("success", "failure", "skipped", "cancelled", "missing"):
            results = {k: {"result": "success"} for k in ("products", "plan", "static", "shard")}
            if state == "missing":
                del results["shard"]
            else:
                results["shard"]["result"] = state
            env = dict(os.environ, RESULTS=json.dumps(results))
            self.assertIs(subprocess.run(["bash", "-c", grep], env=env).returncode == 0, state == "success")
        self.assertIn("on:\n  workflow_dispatch:\npermissions:", text)
        self.assertNotIn("pull_request_target", text)
        self.assertNotIn("continue-on-error", text)
        self.assertNotIn("secrets.", text)


if __name__ == "__main__":
    unittest.main()

"""Offline negative cases for the pilot adapter; never invokes Xcode or a device."""
import copy
import json
import os
import re
from contextlib import ExitStack
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest
from unittest.mock import patch

import split_pilot as pilot
import sim_products
import test_shards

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
        key = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
        kind = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro"
        runtimes = {"runtimes": [{"identifier": key, "isAvailable": True, "version": "27.3.1", "buildversion": "TEST"}]}
        devices = {"devices": {key: [{"deviceTypeIdentifier": kind, "isAvailable": True, "udid": "existing"}]}}
        self.assertEqual(pilot.select_simulator(devices, runtimes, "27.3"), {"runtime": key, "build": "TEST", "type": kind})
        for bad, sdk in ((devices, "26.1"), ({"devices": {}}, "27.3")):
            with self.assertRaises(ValueError):
                pilot.select_simulator(bad, runtimes, sdk)

    @patch.dict(os.environ, {"GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "1"})
    def test_full_receipt_pipeline_with_synthetic_xctest_output(self):
        """Actual planner, receipt, collection and verdict, but NO Xcode/simulator."""
        base = ["python3", str(pilot.CI / "test_shards.py")]
        plan = json.loads(subprocess.check_output([*base, "plan", "--mode", "full"]))
        sdk = "27.3"
        rt = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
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
                                           PRODUCT_SHA256="1" * 64, MILES_PREWARM_SIMULATOR="false"))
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
                        # Model a serial log interleaved with an unrelated UIKit diagnostic.
                        kwargs["stdout"].write("UIKit warning ... Test Case partial console text\n")
                        simulated.append("test")
                    elif command[:5] == ["xcrun", "xcresulttool", "get", "test-results", "tests"]:
                        self.assertEqual(command[-1], str(scratch / "Test.xcresult"))
                        suites = {}
                        for case in part["expected"]:
                            bundle, klass, method = case.split("/")
                            suites.setdefault(klass, []).append(dict(nodeType="Test Case", name=method + "()",
                                nodeIdentifier=klass + "/" + method + "()", result="Passed",
                                nodeIdentifierURL=f"test://com.apple.xcode/MilesWrite/{bundle}/{klass}/{method}"))
                        children = [dict(nodeType="Test Suite", name=k, result="Passed", children=v)
                                    for k, v in suites.items()]
                        target = dict(nodeType="UI test bundle" if shard == "ui" else "Unit test bundle",
                                      name=bundle, result="Passed", children=children)
                        json.dump({"testNodes": [dict(nodeType="Test Plan", name="MilesWrite", result="Passed",
                                                     children=[target])]}, kwargs["stdout"])
                        simulated.append("tree")
                    elif command[:5] == ["xcrun", "xcresulttool", "get", "test-results", "summary"]:
                        self.assertEqual(command[-1], str(scratch / "Test.xcresult"))
                        json.dump(dict(result="Passed", expectedFailures=0, failedTests=0, skippedTests=0,
                                       totalTestCount=len(part["expected"]), passedTests=len(part["expected"])),
                                  kwargs["stdout"])
                        simulated.append("summary")
                    else:
                        return actual_run(command, **kwargs)
                    return subprocess.CompletedProcess(command, 0)

                with patch.dict(os.environ, SHARD=shard, MILES_PARALLEL_CORE=str(shard == "core").lower()), \
                        patch.object(subprocess, "run", side_effect=fake), \
                        patch.object(subprocess, "check_output", return_value="01234567-1234-1234-1234-0123456789AB"):
                    pilot.run(scratch)
                self.assertEqual(simulated, ["test", "summary", "tree"])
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

    def test_structured_evidence_never_accepts_a_retry_or_a_different_case(self):
        plan = test_shards.checkout_plan("full")
        ids = plan["shards"]["core"]["expected"]
        self.assertEqual(set(ids), sim_products.PARALLEL_CORE)
        self.assertEqual({s.split("/")[1] for s in ids}, {"InkModelTests", "TutorStudioTests"})

        def node(kind, name, **kwargs):
            return dict(nodeType=kind, name=name, result="Passed", **kwargs)
        suites = {}
        for case in ids:
            _, suite, method = case.split("/")
            suites.setdefault(suite, []).append(node("Test Case", method + "()",
                nodeIdentifier=suite + "/" + method + "()",
                nodeIdentifierURL=f"test://com.apple.xcode/MilesWrite/MilesWriteTests/{suite}/{method}"))
        def tree(bundle, groups):
            return {"testNodes": [node("Test Plan", "MilesWrite", children=[
                node("Unit test bundle", bundle, children=[
                    node("Test Suite", s, children=ls) for s, ls in groups.items()])])]}
        summary = dict(result="Passed", expectedFailures=0, failedTests=0, skippedTests=0,
                       totalTestCount=len(ids), passedTests=len(ids))
        self.assertEqual(test_shards.structured_receipt(plan, "core", tree("MilesWriteTests", suites), summary),
                         test_shards.expected_receipt(plan, "core"))
        case = suites["InkModelTests"][0]
        for bundle, change in [("MilesWriteUITests", [case]), ("MilesWriteTests", []),
                               ("MilesWriteTests", [case, case]),
                               ("MilesWriteTests", [{**case, "result": "Skipped"}]),
                               ("MilesWriteTests", [{**case, "nodeIdentifier": "Other/testCase()"}]),
                               ("MilesWriteTests", [{**case, "nodeIdentifierURL": case["nodeIdentifierURL"]
                                                      .replace("/MilesWriteTests/", "/MilesWriteUITests/")}]),
                               ("MilesWriteTests", [{**case, "nodeIdentifierURL": case["nodeIdentifierURL"]
                                                      .rsplit("/", 1)[0] + "/testDifferent"}]),
                               ("MilesWriteTests", [{**case, "children": [node("Repetition", "1")]}])]:
            altered = {**suites, "InkModelTests": [*change, *suites["InkModelTests"][1:]]}
            with self.subTest(bundle=bundle, change=change), self.assertRaises(ValueError):
                test_shards.structured_receipt(plan, "core", tree(bundle, altered), summary)
        for shard, totals in [("ui", summary), ("core", {**summary, "failedTests": 1}),
                              ("core", {**summary, "skippedTests": 1}),
                              ("core", {**summary, "totalTestCount": len(ids) + 1}),
                              ("core", {**summary, "expectedFailures": 1})]:
            with self.assertRaises(ValueError):
                test_shards.structured_receipt(plan, shard, tree("MilesWriteTests", suites), totals)

    def test_ui_receipt_allows_only_known_diagnostic_leaves_and_rejects_new_schema(self):
        plan = test_shards.checkout_plan("full")
        expected = plan["shards"]["ui"]["expected"]
        suites = {}
        for case in expected:
            _, suite, method = case.split("/")
            suites.setdefault(suite, []).append(dict(nodeType="Test Case", name=method + "()",
                nodeIdentifier=suite + "/" + method + "()", result="Passed",
                nodeIdentifierURL=f"test://com.apple.xcode/MilesWrite/MilesWriteUITests/{suite}/{method}"))
        leaf = next(iter(suites.values()))[0]
        warning = dict(nodeType="Runtime Warning", name="Synthetic interleaved UIKit diagnostic")
        leaf["children"] = [warning]
        tree = {"testNodes": [dict(nodeType="Test Plan", name="MilesWrite", result="Passed", children=[
            dict(nodeType="UI test bundle", name="MilesWriteUITests", result="Passed", children=[
                dict(nodeType="Test Suite", name=name, result="Passed", children=cases)
                for name, cases in suites.items()])])]}
        summary = dict(result="Passed", expectedFailures=0, failedTests=0, skippedTests=0,
                       totalTestCount=len(expected), passedTests=len(expected))
        self.assertEqual(test_shards.structured_receipt(plan, "ui", tree, summary),
                         test_shards.expected_receipt(plan, "ui"))
        for malformed in (None, [], {}, {"testNodes": [tree["testNodes"][0]] * 2}):
            with self.subTest(tree=malformed), self.assertRaises(ValueError):
                test_shards.structured_receipt(plan, "ui", malformed, summary)
        for invalid in ({**warning, "result": "Passed"}, {"nodeType": "Unknown", "name": "Schema changed"}):
            leaf["children"] = [invalid]
            with self.subTest(notice=invalid), self.assertRaises(ValueError):
                test_shards.structured_receipt(plan, "ui", tree, summary)

    def test_prewarm_uses_only_owned_device_and_waits_before_tests(self):
        uid = "01234567-1234-1234-1234-0123456789AB"
        spec = dict(runtime="rt", type="iPad", build="test")
        repo = "duyufansh2008/Goodnotebility"
        env = dict(SHARD="ui", GITHUB_RUN_ID="23", GITHUB_RUN_ATTEMPT="2", GITHUB_SHA="f"*40, PRODUCT_SHA256="0"*64,
                   SIM_SPEC=json.dumps(spec), MILES_PREWARM_SIMULATOR="true", GITHUB_EVENT_NAME="workflow_dispatch",
                   GITHUB_REF="refs/heads/main", GITHUB_REPOSITORY=repo, RUNNER_ENVIRONMENT="github-hosted",
                   GITHUB_WORKFLOW_REF=repo+"/.github/workflows/ios-split-pilot.yml@refs/heads/main")
        with patch.dict(os.environ, env, clear=True), tempfile.TemporaryDirectory() as td:
            work = Path(td)
            (work / "plan.json").write_text(json.dumps(BASE))
            marker = work / "owned-device"
            calls = []
            inventory = {"devices": {"rt": [dict(udid=uid, name=pilot.owned_name(work), isAvailable=True,
                                                 deviceTypeIdentifier=spec["type"])]}}
            def fake_output(cmd, **kw):
                calls.append(cmd)
                if cmd[2] == "create":
                    self.assertEqual(cmd[3:], [pilot.owned_name(work), spec["type"], spec["runtime"]])
                    return uid
                self.assertEqual(cmd[2:], ["list", "devices", "--json"])
                return json.dumps(inventory)
            def fake_run(cmd, **kw):
                calls.append(cmd)
                if cmd[:2] == ["xcrun", "simctl"]:
                    self.assertEqual(cmd[3].upper(), uid)
                    if cmd[2] == "boot":
                        self.assertEqual(marker.read_text(), uid)  # cleanup survives a failed boot/download
                    if cmd[2] in ("boot", "bootstatus"):
                        self.assertTrue(kw["check"])
                        self.assertGreater(kw["timeout"], 0)
                elif cmd[1].endswith("/sim_products.py"):
                    self.assertEqual(cmd[2], "test")
                    self.assertEqual(cmd[cmd.index("--device")+1], uid)
                elif cmd[1] != "xcresulttool" and not cmd[1].endswith("/test_shards.py"):
                    self.fail(f"unexpected subprocess {cmd}")
                return subprocess.CompletedProcess(cmd, 0)
            with patch.object(pilot, "check_runtime") as rt, patch.object(subprocess, "run", side_effect=fake_run), \
                    patch.object(subprocess, "check_output", side_effect=fake_output):
                pilot.prewarm(work)
                self.assertEqual([c[2] for c in calls], ["create", "boot"])
                with self.assertRaises(ValueError):
                    pilot.prewarm(work)
                pilot.run(work)
                pilot.cleanup(work)
                actions = [c[2] if c[:2] == ["xcrun","simctl"] else c[1].split("/")[-1] for c in calls]
                self.assertEqual(actions, ["create","boot","list","bootstatus","sim_products.py",
                                           "xcresulttool","xcresulttool","test_shards.py","list","shutdown","delete"])
                self.assertEqual(rt.call_count, 2)
                self.assertFalse(marker.exists())

    def test_prewarm_rejects_foreign_stale_or_unsafe_lease(self):
        uid = "FEDCBA98-1234-1234-1234-0123456789AB"
        env = dict(GITHUB_RUN_ID="9", GITHUB_RUN_ATTEMPT="1", SHARD="ink", MILES_PREWARM_SIMULATOR="true")
        with patch.dict(os.environ, env), tempfile.TemporaryDirectory() as td:
            work=Path(td)
            marker=work / "owned-device"
            with self.assertRaises(ValueError):
                pilot.checked_lease(work)
            marker.write_text(uid)
            dev = dict(udid=uid, name=pilot.owned_name(work), isAvailable=True, deviceTypeIdentifier="ipad")
            spec = dict(runtime="rt", type="ipad", build="test")
            for devices in ([], [dev, dev], [{**dev, "name":"other-owner"}], [{**dev, "udid":"other"}]):
                with patch.object(subprocess, "check_output", return_value=json.dumps({"devices":{"rt": devices}})), \
                        patch.object(subprocess, "run") as run:
                    with self.assertRaises(ValueError):
                        pilot.cleanup(work)
                    run.assert_not_called()
            for runtime, change in [("old", {}), ("rt", {"isAvailable": False}), ("rt", {"deviceTypeIdentifier":"other"})]:
                with patch.object(subprocess, "check_output", return_value=json.dumps({"devices":{runtime:[{**dev,**change}]}})), \
                        self.assertRaises(ValueError):
                    pilot.checked_lease(work, spec)
            marker.unlink()
            (work/"foreign").write_text(uid)
            marker.symlink_to(work/"foreign")
            with patch.object(subprocess, "check_output") as cmd, self.assertRaises(ValueError):
                pilot.checked_lease(work)
            cmd.assert_not_called()

    def test_prewarm_refuses_unauthorized_runners_before_device_creation(self):
        repo = "duyufansh2008/Goodnotebility"
        env = dict(GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/main", GITHUB_REPOSITORY=repo,
                   GITHUB_WORKFLOW_REF=repo+"/.github/workflows/ios-split-pilot.yml@refs/heads/main",
                   MILES_PREWARM_SIMULATOR="true", RUNNER_ENVIRONMENT="self-hosted", MILES_DISPOSABLE_MAC="true", SHARD="ui")
        with patch.dict(os.environ, env, clear=True):
            pilot.check_prewarm_context()
            for key, value in (("GITHUB_EVENT_NAME", "pull_request"), ("GITHUB_REF","refs/heads/topic"),
                               ("GITHUB_REPOSITORY","other/fork"), ("SHARD","missing"), ("GITHUB_WORKFLOW_REF","bad"),
                               ("MILES_PREWARM_SIMULATOR","false"), ("MILES_DISPOSABLE_MAC","false")):
                with patch.dict(os.environ, {key:value}), patch.object(pilot,"create_owned") as create, self.assertRaises(ValueError):
                    pilot.prewarm(Path("."))
                create.assert_not_called()

    def test_failed_boot_leaves_lease_for_cleanup_but_does_not_touch_another_ipad(self):
        uid = "B72A6DD4-51E5-48CB-B467-DABFF42C967B"
        with tempfile.TemporaryDirectory() as td, patch.dict(
                os.environ, SHARD="ui", GITHUB_RUN_ID="9", GITHUB_RUN_ATTEMPT="2",
                SIM_SPEC='{"runtime":"rt","type":"ipad"}', MILES_PREWARM_SIMULATOR="true"):
            work = Path(td)
            (work / "plan.json").write_text(json.dumps(BASE))
            devices = {"devices": {"rt": [{"name": "another job's iPad",
                                            "udid": "D52DC94C-FB9D-41BE-A024-8D178B110EBB"},
                                           {"name": pilot.owned_name(work), "udid": uid}]}}

            def run(argv, **kwargs):
                self.assertEqual(argv[3], uid)
                if argv[2] == "boot":
                    raise subprocess.CalledProcessError(1, argv)
                return subprocess.CompletedProcess(argv, 0)

            with patch.object(pilot, "check_prewarm_context"), patch.object(pilot, "check_runtime"), \
                    patch.object(subprocess, "check_output", side_effect=[uid,json.dumps(devices)]), \
                    patch.object(subprocess, "run", side_effect=run) as command:
                with self.assertRaises(subprocess.CalledProcessError):
                    pilot.prewarm(work)
                self.assertFalse((work / "receipts").exists())
                self.assertEqual((work / "owned-device").read_text(), uid)
                pilot.cleanup(work)
                self.assertEqual([c.args[0][2] for c in command.call_args_list], ["boot","shutdown","delete"])

    def test_prewarm_failure_is_not_a_cold_retry_or_a_passing_receipt(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td)
            (work/"plan.json").write_text(json.dumps(BASE))
            with patch.dict(os.environ, SHARD="ui", MILES_PREWARM_SIMULATOR="true", SIM_SPEC="{}"), \
                    patch.object(pilot,"check_prewarm_context"), patch.object(pilot,"check_runtime"), \
                    patch.object(pilot,"checked_lease",return_value="owned"), patch.object(pilot,"create_owned") as create, \
                    patch.object(subprocess,"run",side_effect=subprocess.TimeoutExpired("bootstatus",180)) as cmd:
                with self.assertRaises(subprocess.TimeoutExpired):
                    pilot.run(work)
                self.assertEqual(cmd.call_args.args[0], ["xcrun","simctl","bootstatus","owned"])
                create.assert_not_called()
                self.assertFalse((work/"receipts").exists())

    def test_prewarm_workflow_default_order_and_timing_isolation(self):
        workflow = WORKFLOW.read_text()
        self.assertRegex(workflow, r"prewarm_simulator:\n[^\n]*\n *type: boolean\n *required: false\n *default: false")
        shard = workflow.split("  shard:\n", 1)[1].split("  verdict:\n", 1)[0]
        operations = ["Require this exact attempt", "if: inputs.prewarm_simulator", "/split_pilot.py prewarm",
                      "uses: actions/download-artifact", "/split_pilot.py run", "/split_pilot.py cleanup"]
        positions = [shard.index(op) for op in operations]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("if: always() && steps.setup.outputs.work != ''", shard)
        self.assertIn("inputs.prewarm_simulator && ' Prewarm' || ''", shard)

    def test_manual_workflow_dependency_graph(self):
        # Inspect the checked-in job headers without a runtime YAML dependency.
        workflow = WORKFLOW.read_text()
        headers = re.split(r"(?m)^  ([a-z][a-z0-9_-]*): *\n", workflow.split("jobs:\n", 1)[1])
        jobs = dict(zip(headers[1::2], headers[2::2]))
        expected = {"authorize": set(), "plan": {"authorize"}, "static": {"authorize"},
                    "products": {"authorize"}, "shard": {"products", "plan"},
                    "verdict": {"authorize", "static", "plan", "products", "shard"}}
        self.assertEqual(set(jobs), set(expected))
        for job, deps in expected.items():
            with self.subTest(job=job):
                header = jobs[job].split("    steps:", 1)[0]
                line = re.search(r"(?m)^    needs: (.+)$", header)
                actual = set(line.group(1).strip("[]").split(", ")) if line else set()
                self.assertEqual(actual, deps)
                if deps == {"authorize"}:
                    self.assertIn("if: needs.authorize.outputs.attempt == github.run_attempt", header)
        self.assertNotIn("uses:", jobs["authorize"])  # do not execute checkout code before trust
        for job in expected.keys() - {"authorize"}:
            self.assertIn("ref: ${{ github.sha }}", jobs[job])
            self.assertIn("persist-credentials: false", jobs[job])
        self.assertIn("if: always()", jobs["verdict"])
        self.assertIn("artifact-ids: ${{ needs.products.outputs.id }}", jobs["shard"])
        self.assertIn('"$GITHUB_RUN_ATTEMPT" == "$PRODUCT_ATTEMPT"', jobs["shard"])
        self.assertIn('"$GITHUB_RUN_ATTEMPT" == "$PLAN_ATTEMPT"', jobs["shard"])
        events = workflow.split("on:\n", 1)[1].split("\npermissions:", 1)[0]
        self.assertEqual(re.findall(r"(?m)^  ([a-z_]+):", events), ["workflow_dispatch"])
        for forbidden in ("pull_request_target", "continue-on-error", "secrets."):
            self.assertNotIn(forbidden, workflow)

    def test_manual_compile_comparison_limits(self):
        workflow = WORKFLOW.read_text()
        self.assertIn("options: ['4', '5', '6', '8']", workflow)
        self.assertIn('--jobs "$COMPILE_JOBS"', workflow)
        self.assertIn("sysctl -n hw.physicalcpu", workflow)
        self.assertLess(workflow.index('case "$COMPILE_JOBS"'), workflow.index("sim_products.py build"))
        self.assertEqual(workflow.count("-ge 40"), 2)

    def test_real_workflow_authorizes_only_exact_current_main_and_this_attempt(self):
        text = WORKFLOW.read_text()
        auth = text.split("  authorize:\n", 1)[1].split("\n  plan:", 1)[0]
        guard = textwrap.dedent(auth.split("        run: |\n", 1)[1])
        mock = """gh() {
          [[ "$#" == 4 && "$1" == api && "$2" == "repos/$GITHUB_REPOSITORY/git/ref/heads/main" &&
             "$3" == --jq && "$4" == .object.sha ]] || return 42
          printf '%s\\n' "$MOCK_SHA"
          return "$MOCK_GH_RC"
        }
        """
        sha = "a" * 40
        valid = dict(GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REPOSITORY="duyufansh2008/Goodnotebility",
                     GITHUB_REF="refs/heads/main", GITHUB_SHA=sha, GITHUB_RUN_ATTEMPT="3",
                     MOCK_SHA=sha, MOCK_GH_RC="0")
        for change in ({}, {"GITHUB_REPOSITORY": "other/fork"}, {"GITHUB_EVENT_NAME": "pull_request"},
                       {"GITHUB_REF": "refs/heads/topic"}, {"GITHUB_REF": "refs/tags/ios-v1"},
                       {"MOCK_SHA": "b" * 40}, {"GITHUB_SHA": "short", "MOCK_SHA": "short"},
                       {"GITHUB_RUN_ATTEMPT": "0"}, {"MOCK_GH_RC": "1"}):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / "output"
                env = dict(os.environ, **valid, GITHUB_OUTPUT=str(output))
                env.update(change)
                code = subprocess.run(["bash", "-c", mock + guard], env=env).returncode
                self.assertEqual(code == 0, not change)
                if change:
                    self.assertFalse(output.exists())
                else:
                    self.assertEqual(output.read_text(), "attempt=3\n")

    def test_real_verdict_rejects_each_missing_or_unsuccessful_dependency(self):
        text = WORKFLOW.read_text()
        gate = next(line.strip() for line in text.splitlines() if line.strip().startswith("jq -e 'keys =="))
        baseline = dict.fromkeys(("authorize", "plan", "products", "shard", "static"), {"result": "success"})

        def accepts(results):
            env = dict(os.environ, RESULTS=json.dumps(results))
            return subprocess.run(["bash", "-c", gate], env=env).returncode == 0

        self.assertTrue(accepts(baseline))
        self.assertFalse(accepts(dict(baseline, unexpected={"result": "success"})))
        for job in baseline:
            for state in ("failure", "skipped", "cancelled", "missing"):
                with self.subTest(job=job, state=state):
                    results = dict(baseline)
                    if state == "missing":
                        del results[job]
                    else:
                        results[job] = {"result": state}
                    self.assertFalse(accepts(results))


if __name__ == "__main__":
    unittest.main()

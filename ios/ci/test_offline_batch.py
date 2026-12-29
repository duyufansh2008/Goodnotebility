"""Synthetic provenance checks: no GitHub, Xcode or runner required by these unit cases."""
import io
import json
from pathlib import Path
import stat
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import offline_gate as gate


BASE, MID, HEAD, TESTED, TREE = ("a" * 40, "b" * 40, "c" * 40, "d" * 40, "e" * 40)
STEPS = [gate.BATCH_TEST_STEP, gate.BATCH_UPLOAD_STEP]
REPO = dict(id=gate.REPO_ID, full_name=gate.REPO, private=False)
RUN = dict(id=30, run_attempt=2, head_sha=BASE, head_branch="main", event="schedule",
           path=f".github/workflows/{gate.BATCH_WORKFLOW}", status="completed", conclusion="success",
           repository=REPO, head_repository=REPO, actor=dict(login=gate.OWNER), triggering_actor=dict(login=gate.OWNER))
MEMBERS = [dict(pr=12, head="1" * 40), dict(pr=13, head="2" * 40)]


def fixture(edit=None, *, job_steps=STEPS, artifact=True, mode=stat.S_IFREG, member_order=MEMBERS, latest=None, run=RUN):
    rid, attempt = run["id"], run["run_attempt"]
    proof = dict(version=2, kind="auto-batch", base=BASE, merge=TESTED, run=rid, attempt=attempt,
                 inputs=dict(tree=TREE, packages="same"), members=MEMBERS, skipped=[])
    if edit:
        proof.update(edit)

    def get(path, binary=False):
        if path.startswith("actions/workflows/"):
            return dict(workflow_runs=[run])
        if path == f"actions/runs/{rid}":
            return run if latest is None else latest
        if path == f"actions/runs/{rid}/attempts/{attempt}/jobs?per_page=100":
            return dict(jobs=[dict(name="native", run_id=rid, run_attempt=attempt, head_sha=BASE, status="completed",
                conclusion="success", steps=[dict(name=s, conclusion="success") for s in job_steps])])
        if path == f"actions/runs/{rid}/artifacts?name={gate.BATCH_ARTIFACT}-{attempt}":
            return dict(artifacts=[dict(name=f"{gate.BATCH_ARTIFACT}-{attempt}", id=rid + 10,
                                        expired=False, size_in_bytes=500)] if artifact else [])
        if path == f"actions/artifacts/{rid + 10}/zip" and binary:
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w") as archive:
                entry = zipfile.ZipInfo(gate.BATCH_FILE)
                entry.create_system = 3
                entry.external_attr = (mode | 0o644) << 16
                archive.writestr(entry, json.dumps(proof))
            return buf.getvalue()
        for sha, member in zip((MID, HEAD), member_order):
            if path == f"commits/{sha}/pulls":
                return [dict(merged_at="now", number=member["pr"], merge_commit_sha=sha,
                             base=dict(ref="main", repo=REPO), head=dict(sha=member["head"], repo=REPO))]
        raise AssertionError(path)

    return get, proof


class CancelledNotifications(unittest.TestCase):
    wake = dict(RUN, id=31, run_attempt=1, event="workflow_run", conclusion="cancelled")

    def lookup(self, wakes, *, jobs=None, refreshed=None, tree=TREE):
        get, proof = fixture()
        initial = [RUN, *wakes]
        lists = iter([initial, initial if refreshed is None else refreshed])
        self.probes = []

        def read(path, binary=False):
            if path == gate.BATCH_RUNS:
                return {"workflow_runs": next(lists)}
            if path.startswith("actions/artifacts?"):
                return dict(artifacts=[dict(name="offline-auto-batch-2", workflow_run=dict(id=30))])
            if path.endswith("/attempts/1/jobs?per_page=100"):
                self.probes.append(path)
                if callable(jobs):
                    return jobs()
                if isinstance(jobs, Exception):
                    raise jobs
                return {"total_count": 0, "jobs": []} if jobs is None else jobs
            return get(path, binary)

        result = gate.find_batch([HEAD, MID, BASE], tree, read, lambda *_: None)
        self.assertEqual(result, proof)

    def test_only_recheck_wakes_newer_than_an_exact_receipt_on_its_base(self):
        wakes = [dict(self.wake, id=n) for n in range(31, 43)]
        self.lookup([*wakes, dict(self.wake, id=29), dict(self.wake, id=43, head_sha=MID)])
        self.assertCountEqual(self.probes, [
            f"actions/runs/{w['id']}/attempts/1/jobs?per_page=100" for w in wakes])
        with self.assertRaises(ValueError):
            self.lookup(wakes, tree=MID)
        self.assertEqual(self.probes, [])

    def test_scheduled_wake_requires_two_empty_reads_and_stable_ownership(self):
        wake = dict(self.wake, event="schedule")
        self.lookup([wake])
        self.assertEqual(self.probes, ["actions/runs/31/attempts/1/jobs?per_page=100"] * 2)
        for changed in (dict(total_count=1, jobs=[dict(name="select")]), dict(total_count=False, jobs=[]),
                        dict(total_count=0, jobs=[{}]), {}, dict(total_count=1, jobs=[])):
            reads = iter([dict(total_count=0, jobs=[]), changed])
            with self.assertRaises(ValueError):
                self.lookup([wake], jobs=lambda: next(reads))
        for edit in (dict(run_attempt=2), dict(conclusion="failure"), dict(head_branch="feature"),
                     dict(actor=dict(login="other")), dict(triggering_actor=None), dict(repository=None)):
            with self.assertRaises(ValueError):
                self.lookup([dict(wake, **edit)])
            self.assertEqual(self.probes, [])
        with self.assertRaises(ValueError):
            self.lookup([wake], refreshed=[RUN, dict(wake, event="workflow_run")])

    def test_diagnostics_do_not_quote_untrusted_errors(self):
        self.assertNotIn("private", gate.miss_reason(ValueError("private")))
        self.assertEqual(gate.miss_reason(TimeoutError()), "查询超时")
        self.assertNotEqual(gate.miss_reason(ValueError("receipt base changed")),
                            gate.miss_reason(ValueError("receipt tree changed")))

    def test_started_or_uncertain_cancellations_still_block_the_receipt(self):
        for jobs in [dict(total_count=1, jobs=[dict(name="select")]), dict(total_count=1, jobs=[]),
                     dict(total_count=0, jobs=[dict(name="native")]), dict(total_count=False, jobs=[]),
                     dict(total_count=0), dict(jobs=[]), {}]:
            with self.subTest(jobs=jobs), self.assertRaises(ValueError):
                self.lookup([self.wake], jobs=jobs)
        with self.assertRaises(TimeoutError):
            self.lookup([self.wake], jobs=TimeoutError())

    def test_never_exempt_reruns_manual_untrusted_or_failed_workflows(self):
        for change in [dict(run_attempt=2), dict(status="in_progress"), dict(conclusion="failure"),
                       dict(event="workflow_dispatch"), dict(event="push"), dict(head_branch="other"),
                       dict(path="another.yml"), dict(head_repository=None), dict(actor=dict(login="other"))]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.lookup([dict(self.wake, **change)])
            self.assertEqual(self.probes, [])

    def test_recheck_attempts_provenance_and_new_failures_after_job_lookups(self):
        for latest in [[RUN], [self.wake], [RUN, dict(self.wake, run_attempt=2)],
                       [RUN, dict(self.wake, triggering_actor=dict(login="outside"))],
                       [dict(RUN, run_attempt=3), self.wake], [RUN, self.wake, dict(RUN, id=32, conclusion="failure")]]:
            with self.subTest(latest=latest), self.assertRaises(ValueError):
                self.lookup([self.wake], refreshed=latest)

    def test_notification_lookup_is_bounded(self):
        with self.assertRaises(ValueError):
            self.lookup([dict(self.wake, id=n) for n in range(31, 48)])
        self.assertEqual(self.probes, [])
        with patch.object(gate.time, "monotonic", side_effect=[0, 31]), self.assertRaises(ValueError):
            self.lookup([self.wake])


class BatchReceipts(unittest.TestCase):
    def test_only_exact_ordered_final_composition_is_promoted(self):
        get, proof = fixture()
        deltas = []
        self.assertEqual(gate.find_batch([HEAD, MID, BASE], TREE, get,
                                       lambda base, head: deltas.append((base, head))), proof)
        self.assertEqual(deltas, [(MID, HEAD), (BASE, MID)])
        for chain, tree, checked_get in [
            ([HEAD, MID, BASE], "f" * 40, get),
            ([MID, BASE], TREE, get),
            ([HEAD, MID, "9" * 40], TREE, get),
            ([HEAD, MID, BASE], TREE, fixture(member_order=list(reversed(MEMBERS)))[0]),
        ]:
            with self.subTest(chain=chain, tree=tree), self.assertRaises(ValueError):
                gate.find_batch(chain, tree, checked_get, lambda *_: None)

    def test_empty_queue_wake_is_not_a_test_and_cannot_hide_last_exact_batch(self):
        get, proof = fixture()
        newer = dict(RUN, id=31)

        def read(path, binary=False):
            if path.startswith("actions/workflows/"):
                return dict(workflow_runs=[RUN, newer])
            if path.startswith("actions/runs/31/"):
                return {"jobs": [dict(name="native", run_id=31, run_attempt=2, head_sha=BASE,
                                      status="completed", conclusion="skipped")]}
            return get(path, binary)

        self.assertEqual(gate.find_batch([HEAD, MID, BASE], TREE, read, lambda *_: None), proof)
        for outcome in ("failure", "cancelled"):
            newer["conclusion"] = outcome
            with self.assertRaises(ValueError):
                gate.find_batch([HEAD, MID, BASE], TREE, read, lambda *_: None)

    def test_newer_attempt_failure_cannot_fall_back_to_older_same_base_receipt(self):
        older_get, _ = fixture()
        newer = dict(RUN, id=31)
        newer_get, _ = fixture(run=newer, latest=dict(newer, run_attempt=3, status="in_progress", conclusion=None))

        def read(path, binary=False):
            if path.startswith("actions/workflows/"):
                return dict(workflow_runs=[RUN, newer])
            if path == "actions/runs/31" or path.startswith("actions/runs/31/") or path == "actions/artifacts/41/zip":
                return newer_get(path, binary)
            return older_get(path, binary)

        with self.assertRaises(ValueError):
            gate.find_batch([HEAD, MID, BASE], TREE, read, lambda *_: None)

    def test_many_inspections_do_not_evict_proof_or_hide_newer_failure(self):
        get, proof = fixture()
        wakes = [dict(RUN, id=n) for n in range(31, 55)]

        def read(path, binary=False):
            if path.startswith("actions/workflows/"):
                self.assertIn("per_page=100", path)
                return dict(workflow_runs=wakes + [RUN])
            if path.startswith("actions/artifacts?"):
                return dict(artifacts=[dict(name="offline-auto-batch-2", workflow_run=dict(id=30))])
            return get(path, binary)

        self.assertEqual(gate.find_batch([HEAD, MID, BASE], TREE, read, lambda *_: None), proof)
        with self.assertRaises(ValueError):
            gate.find_batch([HEAD, MID, BASE], MID, read, lambda *_: None)
        wakes[-1]["conclusion"] = "failure"
        with self.assertRaises(ValueError):
            gate.find_batch([HEAD, MID, BASE], TREE, read, lambda *_: None)

    def test_failed_missing_partial_skipped_and_symlink_receipts_are_not_reused(self):
        cases = [
            fixture(artifact=False)[0],
            fixture(latest=dict(RUN, head_repository=dict(REPO, id=123)))[0],
            fixture(job_steps=[gate.BATCH_TEST_STEP])[0],
            fixture(edit=dict(skipped=["MilesWriteUITests/Anything/testMissing"]))[0],
            fixture(edit=dict(attempt=1))[0],
            fixture(latest=dict(RUN, run_attempt=3, status="in_progress", conclusion=None))[0],
            fixture(edit=dict(members=MEMBERS[:1]))[0],
            fixture(mode=stat.S_IFLNK)[0],
        ]
        for get in cases:
            with self.subTest(get=get), self.assertRaises(ValueError):
                gate.find_batch([HEAD, MID, BASE], TREE, get, lambda *_: None)
        get, _ = fixture()
        for run in [dict(RUN, conclusion="failure"), dict(RUN, status="in_progress"),
                    dict(RUN, head_repository=dict(REPO, full_name="outside/other")),
                    dict(RUN, repository=dict(REPO, id=123)), dict(RUN, head_repository=None),
                    dict(RUN, triggering_actor=dict(login="outside")),
                    dict(RUN, path=".github/workflows/another.yml")]:
            with self.subTest(run=run), self.assertRaises(ValueError):
                gate.batch_receipt(run, [HEAD, MID, BASE], TREE, get, lambda *_: None)

    def test_single_member_requires_one_exact_merge_and_all_the_same_gates(self):
        get, proof = fixture(edit=dict(members=MEMBERS[:1]))
        self.assertEqual(gate.find_batch([MID, BASE], TREE, get, lambda *_: None), proof)
        for wrong in [fixture(edit=dict(members=MEMBERS[1:]))[0], fixture()[0],
                      fixture(edit=dict(members=MEMBERS[:1]), job_steps=STEPS[:1])[0]]:
            with self.assertRaises(ValueError):
                gate.find_batch([MID, BASE], TREE, wrong, lambda *_: None)

    def test_swift_test_sources_allowed_but_infrastructure_and_nonregular_paths_fail_closed(self):
        product = b":100644 100644 old new M\0ios/MilesWrite/App/HomeView.swift\0"
        with patch.object(gate.subprocess, "check_output", return_value=product):
            gate.product_delta(BASE, HEAD)
        for path in (b"MilesWriteTests/SettingsTests", b"MilesWriteUITests/HomeTests", b"MilesWriteTests/DocsTests"):
            raw = product + b":100644 100644 old new M\0ios/" + path + b".swift\0"
            for delta in (raw, raw[len(product):]):
                with patch.object(gate.subprocess, "check_output", return_value=delta):
                    gate.product_delta(BASE, HEAD)
        for raw in [
            product + b":100644 120000 old new M\0ios/MilesWriteUITests/HomeTests.swift\0",
            product + b":100644 100644 old new M\0ios/MilesWriteTests/Fixture.json\0",
            product + b":100644 100644 old new M\0ios/TestPlans/UITests.xctestplan\0",
            product + b":100644 100644 old new M\0ios/ci/parallel_gate.py\0",
            product + b":100644 000000 old new D\0ios/MilesWriteUITests/HomeTests.swift\0",
            product + b":100644 100644 old new M\0.github/workflows/ios.yml\0",
            product + b":100644 100644 old new M\0ios/Package.resolved\0",
            product + b":100644 120000 old new M\0ios/MilesWrite/App/Other.swift\0",
            b":100644 100644 old new M\0CHANGELOG.md\0",
        ]:
            with self.subTest(raw=raw), patch.object(gate.subprocess, "check_output", return_value=raw):
                with self.assertRaises(ValueError):
                    gate.product_delta(BASE, HEAD)

    def test_note_is_data_only_and_does_not_replace_product_evidence(self):
        product = b":100644 100644 old new M\0ios/MilesWrite/App/HomeView.swift\0"
        for scope in (b"ios", b"development"):
            note = b":000000 100644 old new A\0changes/" + scope + b"/" + b"b" * 32 + b".md\0"
            with patch.object(gate.subprocess, "check_output", return_value=product + note):
                gate.product_delta(BASE, HEAD)
            for invalid in (note, product + note.replace(b".md", b".py"),
                            product + note.replace(b"100644", b"120000")):
                with patch.object(gate.subprocess, "check_output", return_value=invalid), self.assertRaises(ValueError):
                    gate.product_delta(BASE, HEAD)

    def test_producer_needs_real_original_full_evidence(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            plan = dict(base=BASE, combined_commit=TESTED, combined_tree=TREE, ordered_members=MEMBERS,
                        repository=gate.REPO)
            output = root / "step-output"
            expected = "MilesWriteTests/SettingsTests/testExample"
            environment = dict(GITHUB_REF="refs/heads/main", GITHUB_SHA=BASE, GITHUB_REPOSITORY=gate.REPO,
                               GITHUB_WORKFLOW_REF=f"{gate.REPO}/.github/workflows/{gate.BATCH_WORKFLOW}@refs/heads/main",
                               GITHUB_RUN_ID="30", GITHUB_RUN_ATTEMPT="2", RUNNER_TEMP=temporary, MILES_BATCH="true",
                               MILES_ADAPTIVE="true", MILES_SIMULATOR_CACHE=temporary, GITHUB_OUTPUT=str(output))
            (root / "summary.json").write_text(json.dumps(dict(result="Passed", passedTests=1, failedTests=0,
                                                              skippedTests=0, totalTestCount=1, expectedFailures=0)))
            log = root / "xcodebuild.log"
            line = "Test Case '-[MilesWriteTests.SettingsTests testExample]' passed (0.1 seconds).\n"
            receipt = root / gate.BATCH_FILE
            with patch.dict(gate.os.environ, environment, clear=True), patch.object(gate, "product_delta"), \
                 patch.object(gate, "inventory", return_value={expected}), \
                 patch.object(gate, "inputs", return_value={"tree": TREE}) as inputs:
                log.write_text("")
                gate.batch_record(root, plan)
                self.assertFalse(receipt.exists())
                log.write_text(line)
                (root / "reused-run").write_text("29")
                gate.batch_record(root, plan)
                self.assertFalse(receipt.exists())
                (root / "reused-run").unlink()
                inputs.return_value = {"tree": "f" * 40}
                gate.batch_record(root, plan)
                self.assertFalse(receipt.exists())
                inputs.return_value = {"tree": TREE}
                gate.batch_record(root, plan)
                self.assertEqual(json.loads(receipt.read_text())["members"], MEMBERS)
                self.assertEqual(output.read_text(), "offline_batch=true\n")
                receipt.unlink()
                gate.batch_record(root, dict(plan, ordered_members=MEMBERS[:1]))
                self.assertEqual(json.loads(receipt.read_text())["members"], MEMBERS[:1])

    def test_receipt_archive_cannot_hide_a_second_entry(self):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as archive:
            archive.writestr(gate.BATCH_FILE, "{}")
            archive.writestr("also-not-a-receipt.json", "{}")
        with self.assertRaises(ValueError):
            gate.read_receipt(buf.getvalue(), gate.BATCH_FILE)

    def test_checked_out_environment_still_has_to_match(self):
        _, proof = fixture()
        with tempfile.TemporaryDirectory() as temporary:
            receipt = Path(temporary) / "prior-31.json"
            receipt.write_text(json.dumps(proof))
            environment = dict(GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main", GITHUB_REPOSITORY=gate.REPO,
                               GITHUB_RUN_ID="31", RUNNER_TEMP=temporary, MILES_PRIOR_RECEIPT=str(receipt))
            with patch.dict(gate.os.environ, environment, clear=True), patch.object(gate, "inventory", return_value={"case"}), \
                 patch.object(gate, "sample", return_value={"case"}), patch.object(gate, "inputs") as inputs:
                inputs.return_value = proof["inputs"]
                self.assertEqual(gate.promotion(), 30)
                inputs.return_value = dict(proof["inputs"], packages="changed")
                self.assertIsNone(gate.promotion())
                with patch.dict(gate.os.environ, {"GITHUB_REF": "refs/tags/ios-v9.9.9"}):
                    self.assertIsNone(gate.promotion())


if __name__ == "__main__":
    unittest.main()

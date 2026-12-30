"""Physical PR coverage fixtures. No GitHub writes, device, or Xcode required."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import local_ipad as ipad
import sync_ipad
from offline_gate import LIVE

NOW = 1800000000
HEAD, BASE, MERGE = ("a" * 40, "b" * 40, "c" * 40)
A = "MilesWriteTests/BoardTests/testOne"
B = "MilesWriteUITests/WritingTests/testTwo"
ALL = {A, B} | ipad.HOST_ONLY | ipad.SIMULATOR


class LocalIPadTests(unittest.TestCase):
    def setUp(self):
        self.proof = ipad.encode(HEAD, ALL, {A}, NOW)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.event = self.root / "event"
        self.pr = {"base": {"ref": "main", "sha": BASE}, "user": {"login": ipad.OWNER}, "draft": False,
                   "head": {"sha": HEAD, "repo": {"id": ipad.REPO_ID, "full_name": ipad.REPO}}}
        self.event.write_text(json.dumps(dict(pull_request=self.pr)))
        self.env = dict(GITHUB_REPOSITORY=ipad.REPO, GITHUB_REPOSITORY_ID=str(ipad.REPO_ID),
                        GITHUB_ACTOR=ipad.OWNER, GITHUB_TRIGGERING_ACTOR=ipad.OWNER,
                        GITHUB_EVENT_NAME="pull_request", GITHUB_SHA=MERGE, GITHUB_EVENT_PATH=str(self.event),
                        GITHUB_STEP_SUMMARY=str(self.root / "summary"), MILES_IPAD_PROOF=self.proof)
        self.row = dict(context=ipad.CONTEXT, state="success", creator=dict(login=ipad.OWNER), description=self.proof)

    def test_exact_commit_mapping_and_clock(self):
        self.assertEqual(ipad.decode(self.proof, HEAD, ALL, NOW), {A})
        for head, cases, at in [(BASE, ALL, NOW), (HEAD, ALL | {"extra"}, NOW),
                                (HEAD, ALL, NOW - 1), (HEAD, ALL, NOW + ipad.TTL + 1)]:
            with self.assertRaises(ValueError):
                ipad.decode(self.proof, head, cases, at)
        for invalid in ("", "x" * 200, self.proof.replace("1/", "2/"), self.proof + "\nproof=bad"):
            with self.assertRaises(Exception):
                ipad.decode(invalid, HEAD, ALL, NOW)

    def test_never_credit_unrelated_skipped_or_host_cases(self):
        for invalid in [{LIVE}, set(), ipad.HOST_ONLY, ipad.SIMULATOR, {A, "unknown"}]:
            with self.assertRaises(ValueError):
                ipad.encode(HEAD, ALL, invalid, NOW)

    def test_only_latest_owner_status(self):
        self.assertEqual(ipad.latest([self.row], HEAD, ALL, NOW), self.proof)
        for changes in [dict(state="pending"), dict(state="failure"), dict(creator=dict(login="other"))]:
            self.assertIsNone(ipad.latest([dict(self.row, **changes), self.row], HEAD, ALL, NOW))
        self.assertIsNone(ipad.latest([dict(self.row, context="other")], HEAD, ALL, NOW))

    def test_owner_pr_both_parents_and_same_tree(self):
        commit = " ".join([MERGE, BASE, HEAD])
        with patch.dict(os.environ, self.env):
            with patch.object(ipad, "git", side_effect=[commit, "T", "T"]):
                self.assertEqual(ipad.current_merge(), HEAD)
            for data in [[commit, "T", "U"], [HEAD], [" ".join([MERGE, HEAD, BASE])]]:
                with patch.object(ipad, "git", side_effect=data), self.assertRaises(ValueError):
                    ipad.current_merge()
            for key in ["GITHUB_EVENT_NAME", "GITHUB_REPOSITORY", "GITHUB_ACTOR", "GITHUB_TRIGGERING_ACTOR"]:
                with patch.dict(os.environ, {key: "other"}), self.assertRaises(ValueError):
                    ipad.current_merge()
            self.pr["head"]["repo"]["id"] += 1
            self.event.write_text(json.dumps(dict(pull_request=self.pr)))
            with self.assertRaises(ValueError):
                ipad.current_merge()

    def test_remaining_selection_and_non_transitive_verification(self):
        with patch.dict(os.environ, self.env), patch.object(ipad, "current_merge", return_value=HEAD), \
                patch.object(ipad, "inventory", return_value=ALL), patch.object(ipad.time, "time", return_value=NOW):
            path = self.root / "remaining.txt"
            ipad.subtract(self.root, ipad.only({B}))
            self.assertFalse(path.exists())
            ipad.subtract(self.root, ipad.only({A}))
            self.assertEqual(path.read_text(), "")
            ipad.subtract(self.root, ["-skip-testing:" + LIVE])
            self.assertEqual(path.read_text().splitlines(), ipad.only(ALL - {A}))
            selectors = ipad.only({A, B})
            ipad.subtract(self.root, selectors)
            self.assertEqual(path.read_text().splitlines(), ipad.only({B}))
            summary = dict(result="Passed", totalTestCount=1, passedTests=1, failedTests=0,
                           expectedFailures=0, skippedTests=0)
            (self.root / "summary.json").write_text(json.dumps(summary))
            line = "Test Case '-[MilesWriteUITests.WritingTests testTwo]' passed (0.01 seconds).\n"
            log = self.root / "xcodebuild.log"
            log.write_text(line)
            ipad.verify(self.root, selectors)
            self.assertFalse((self.root / "offline-receipt.json").exists())
            for bad in ["", line * 2, line.replace("testTwo", "testOne")]:
                log.write_text(bad)
                with self.assertRaises(ValueError):
                    ipad.verify(self.root, selectors)

    def test_lookup_and_execution_fail_closed(self):
        with patch.dict(os.environ, self.env), patch.object(ipad, "current_merge", side_effect=ValueError):
            ipad.lookup()
            ipad.subtract(self.root, ipad.only({A}))
            self.assertFalse((self.root / "remaining.txt").exists())

    def test_no_push_when_head_changed(self):
        with patch.dict(os.environ, {"GITHUB_ACTIONS": ""}), \
                patch.object(sync_ipad, "preflight", return_value=("fix/x", BASE)), \
                patch.object(sync_ipad.subprocess, "run") as run, self.assertRaises(ValueError):
            sync_ipad.publish(self.root, "fix/x", HEAD)
        run.assert_not_called()

    def test_clean_topic_owned_by_the_expected_account_only(self):
        url = f"git@github.com:{ipad.REPO}.git"
        for branch in ["main", "release/ios-test", "feature/write-ios", ""]:
            with patch.object(sync_ipad, "git", return_value=branch), self.assertRaises(ValueError):
                sync_ipad.preflight()
        for values in [["fix/x", " M file"], ["fix/x", "", url, "another"]]:
            with patch.object(sync_ipad, "git", side_effect=values), self.assertRaises(ValueError):
                sync_ipad.preflight()
        with patch.object(sync_ipad, "git", side_effect=["fix/x", "", url, url, HEAD]), \
                patch.object(sync_ipad.subprocess, "check_output", return_value=ipad.OWNER):
            self.assertEqual(sync_ipad.preflight(), ("fix/x", HEAD))

    def test_publish_pins_both_push_and_status_to_tested_head(self):
        ref = "refs/heads/fix/x"
        with patch.dict(os.environ, {"GITHUB_ACTIONS": ""}), \
                patch.object(sync_ipad, "preflight", return_value=("fix/x", HEAD)), \
                patch.object(sync_ipad, "receipt", return_value=self.proof), \
                patch.object(sync_ipad, "git", side_effect=[BASE + " " + ref, HEAD + " " + ref]), \
                patch.object(sync_ipad.subprocess, "run") as run:
            with self.assertRaises(ValueError):
                sync_ipad.publish(self.root, "fix/x", HEAD)
            run.assert_called_once_with(["git", "push", "--no-follow-tags", "origin", HEAD + ":" + ref], check=True)
            sync_ipad.publish(self.root, "fix/x", HEAD)
            self.assertEqual(run.call_count, 3)
            self.assertIn(f"repos/{ipad.REPO}/statuses/{HEAD}", run.call_args.args[0])
            self.assertIn("description=" + self.proof, run.call_args.args[0])

    def test_one_real_device_summary_and_exact_case_results(self):
        out = self.root / "result"
        out.mkdir()
        (self.root / "revision").write_text(HEAD)
        (self.root / "xcode.txt").write_text("Xcode 27.3\nBuild version 27C47\n")
        (self.root / "start").write_text(str(NOW - 10))
        (out / "xcodebuild.log").write_text("Test Case '-[MilesWriteTests.BoardTests testOne]' passed (0.12 seconds).\n")
        device = dict(platform="iOS", architecture="arm64", modelName=ipad.PROFILE[2],
                      osVersion="27.3", osBuildNumber="24C65")
        result = dict(devicesAndConfigurations=[dict(device=device)], startTime=NOW-5, finishTime=NOW,
                      result="Passed", expectedFailures=0, failedTests=0, skippedTests=0, passedTests=1,
                      totalTestCount=1)
        with patch.object(ipad.subprocess, "check_output", side_effect=[json.dumps(result), json.dumps(sorted(ALL))]), \
                patch.object(ipad, "verify_methods") as verify:
            self.assertEqual(ipad.receipt(self.root, HEAD, NOW), self.proof)
            verify.assert_called_once_with(out / "Test.xcresult", {A}, set())
        for fields in [dict(result="Failed"), dict(failedTests=1), dict(skippedTests=1), dict(startTime=NOW-30),
                       dict(devicesAndConfigurations=[dict(device=dict(device, platform="iOS Simulator"))])]:
            with patch.object(ipad.subprocess, "check_output", side_effect=[json.dumps(dict(result, **fields)),
                                                                            json.dumps(sorted(ALL))]), \
                    self.assertRaises(ValueError):
                ipad.receipt(self.root, HEAD, NOW)

    def test_no_fallback_to_prior_success_for_a_different_selection(self):
        newer = dict(self.row, description=ipad.encode(HEAD, ALL, {B}, NOW))
        actual = ipad.latest([newer, self.row], HEAD, ALL, NOW)
        self.assertEqual(ipad.decode(actual, HEAD, ALL, NOW), {B})

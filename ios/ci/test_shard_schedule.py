"""No network, Xcode or simulator: real plan + historical REST response fixtures."""
import copy
from datetime import datetime, timedelta, timezone
import subprocess
import unittest

import shard_schedule as sched
import test_shards


class Schedule(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.plan = test_shards.checkout_plan("full")
        cls.rows = sched.rows_for(cls.plan)
        cls.identity = {"xcode": "Xcode 27.3\nBuild version A", "sdk": "B", "arch": "arm64", "config": "Debug"}
        cls.sim = {"type": "iPad-T", "runtime": "iOS-R", "build": "C"}
        cls.device = sched.profile(cls.identity, cls.sim)
        cls.env = dict(GITHUB_REPOSITORY=sched.REPO, GITHUB_EVENT_NAME="workflow_dispatch",
                       GITHUB_REF="refs/heads/main", GITHUB_RUN_NUMBER="20",
                       GITHUB_WORKFLOW_REF=sched.REPO + "/" + sched.WORKFLOW + "@refs/heads/main")

    def run_record(self, n=12):
        return dict(path=sched.WORKFLOW, event="workflow_dispatch", status="completed", conclusion="success",
                    head_branch="main", repository={"full_name": sched.REPO}, head_repository={"full_name": sched.REPO},
                    head_sha="c" * 40, run_number=n, id=n + 100, run_attempt=2,
                    updated_at=(datetime.now(timezone.utc) - timedelta(hours=1)).isoformat())

    def job(self, row, seconds, run):
        start = datetime(2025, 1, 1, tzinfo=timezone.utc)
        return dict(name=f"iPad {row['id']} [t1:{self.device}:{row['inventory']}]",
                    status="completed", conclusion="success", run_id=run["id"], head_branch="main",
                    run_attempt=run["run_attempt"], head_sha=run["head_sha"], labels=["miles-ci"],
                    started_at=start.isoformat(), completed_at=(start + timedelta(seconds=seconds)).isoformat())

    def test_live_inventory_and_sha_proof_are_unchanged(self):
        before = test_shards.canonical(self.plan)
        run = self.run_record()
        jobs = [self.job(row, i+1, run) for i, row in enumerate(self.rows)]
        obs = sched.samples(run, {"total_count": len(jobs), "jobs": jobs})
        order = sched.orders(self.rows, obs)[self.device]["include"]
        self.assertEqual(order, self.rows[::-1])
        self.assertEqual([r["id"] for r in self.rows], [r["id"] for r in self.plan["matrix"]["include"]])
        self.assertEqual(test_shards.canonical(self.plan), before)
        cases = [name for r in order for name in self.plan["shards"][r["id"]]["expected"]]
        self.assertEqual(len(cases), len(set(cases)))
        self.assertFalse(any("testLivePaddleModels" in c for c in cases))

    def test_history_is_a_hint_not_an_input_to_test_selection(self):
        a, b, *tail = self.rows
        def hint(r, seconds):
            return (self.device, r["id"], r["inventory"], seconds)
        hints = [hint(a, n) for n in [2, 100, 3]] + [hint(b, 4)]
        hints += [(self.device, tail[-1]["id"], "f" * 32, 500), (self.device, "injected", "f" * 32, 600)]
        self.assertEqual(sched.orders(self.rows, hints)[self.device]["include"], [b, a, *tail])
        self.assertEqual(sched.orders(self.rows, []), {})
        self.assertEqual(sched.orders(self.rows, [hint(b, 9), hint(a, 9)])[self.device]["include"], self.rows)
        other_device = sched.profile(dict(self.identity, sdk="different"), self.sim)
        self.assertNotIn(other_device, sched.orders(self.rows, hints))

    def test_profiles_and_new_or_changed_tests_invalidate_costs(self):
        for k in self.sim:
            self.assertNotEqual(self.device, sched.profile(self.identity, dict(self.sim, **{k:"new"})))
        for k in self.identity:
            self.assertNotEqual(self.device, sched.profile(dict(self.identity, **{k:"new"}), self.sim))
        for k in ("only", "expected", "skip"):
            plan = copy.deepcopy(self.plan)
            plan["shards"][self.rows[0]["id"]][k].append("new")
            changed = sched.rows_for(plan)
            self.assertNotEqual(self.rows[0], changed[0])
            self.assertEqual(self.rows[1:], changed[1:])

    def test_api_path_scope_attempt_and_duplicate_runs(self):
        run = self.run_record()
        job = self.job(self.rows[0], 10, run)
        calls = []
        def get(path):
            calls.append(path)
            if path.startswith("workflows/"):
                return {"workflow_runs": [run, run, dict(run, event="pull_request")]}
            return {"jobs": [job], "total_count": 1}
        self.assertEqual(len(sched.history(self.env, get)), 1)
        self.assertEqual(calls, ["workflows/ios-split-pilot.yml/runs?branch=main&event=workflow_dispatch&status=success&per_page=3",
                                 "runs/112/attempts/2/jobs?per_page=100"])
        for key in ("GITHUB_REF", "GITHUB_EVENT_NAME", "GITHUB_REPOSITORY", "GITHUB_WORKFLOW_REF"):
            self.assertEqual(sched.history(dict(self.env, **{key:"other"}), lambda _: self.fail("unexpected GET")), [])
        def denied(_):
            raise subprocess.TimeoutExpired("gh", 4)
        self.assertEqual(sched.history(self.env, denied), [])

    def test_reject_untrusted_runs_and_unusable_attempt_evidence(self):
        run = self.run_record()
        for path in (sched.WORKFLOW, sched.WORKFLOW + "@main", sched.WORKFLOW + "@refs/heads/main"):
            self.assertTrue(sched.trusted_run(dict(run, path=path), 20))
        for k, v in (("path",sched.WORKFLOW + "@feature"), ("updated_at", "2001-01-01T00:00:00Z"), ("path","elsewhere.yml"), ("event","pull_request"), ("head_branch","pr/x"),
                     ("repository",{}), ("head_repository",{"full_name":"fork/app"}), ("status","in_progress"),
                     ("conclusion","failure"), ("id",True), ("run_attempt",0), ("run_number",20), ("head_sha","x")):
            self.assertFalse(sched.trusted_run(dict(run, **{k:v}),20))
        job = self.job(self.rows[0], 4, run)
        invalid_jobs = [[job,job], [self.job(self.rows[0], 0, run)],[self.job(self.rows[0],3601,run)]]
        for k, v in (("run_id",4), ("head_sha","0"*40), ("run_attempt",1), ("head_branch","topic"),
                     ("status","in_progress"), ("conclusion","skipped"), ("labels",[]),
                     ("name","shard (old)")):
            invalid_jobs.append([dict(job, **{k:v})])
        for jobs in invalid_jobs:
            self.assertEqual(sched.samples(run, dict(jobs=jobs, total_count=len(jobs))), [])
        self.assertEqual(sched.samples(run, dict(jobs=[job], total_count=2)), [])

    def test_workflow_integrates_cold_fallback_and_stays_manual(self):
        workflow = (test_shards.ROOT / sched.WORKFLOW).read_text()
        for s in ("python3 ios/ci/shard_schedule.py matrix", "python3 ios/ci/shard_schedule.py profile",
                  "fromJSON(needs.plan.outputs.orders)[needs.products.outputs.profile] || fromJSON(needs.plan.outputs.matrix)",
                  "iPad ${{ matrix.id }} [t1:${{ needs.products.outputs.profile }}:${{ matrix.inventory }}]",
                  "max-parallel: 2", 'python3 ios/ci/test_shards.py verify', 'workflow_dispatch:'):
            self.assertIn(s, workflow)
        self.assertNotIn("actions: write", workflow)
        self.assertNotIn("pull_request_target:", workflow)


if __name__ == "__main__":
    unittest.main()

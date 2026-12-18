import contextlib
import copy
import io
import json
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import preview_lookahead as look
from test_merge_candidate import A, B, C, JOBS, MERGE, N, PR, R, REF, RUN

TREE = "d" * 40


class Github:
    """Synthetic GitHub objects; rejects any route outside the read-only protocol."""
    def __init__(self):
        self.pr = copy.deepcopy(PR)
        self.pr["base"]["sha"] = A
        self.git = dict(MERGE, tree={"sha": TREE})
        self.main = A
        self.run = dict(RUN, id=17, run_attempt=2)
        self.listing = {"total_count": 0, "workflow_runs": []}
        self.jobs = {"total_count": 1, "jobs": copy.deepcopy(JOBS)}
        self.jobs["jobs"][0].update(run_id=17, run_attempt=2, head_branch=REF, head_sha=C, status="completed")
        self.ref = C
        self.final = self.run
        self.on_info = None
        self.calls = []

    def with_run(self):
        self.listing = {"total_count": 1, "workflow_runs": [self.run]}
        return self

    def __call__(self, repo, path):
        assert repo == R
        self.calls.append(path)
        if path == f"pulls/{N}":
            return self.pr
        if path == f"git/commits/{C}":
            return self.git
        if path == "git/ref/heads/main":
            return {"object": {"sha": self.main}}
        if path.startswith(f"actions/workflows/{look.WF}/runs?"):
            query = parse_qs(urlsplit(path).query)
            assert query == {"event": ["push"], "branch": [REF], "head_sha": [C], "per_page": ["2"]}
            if self.on_info:
                self.on_info()
            return self.listing
        if path == "git/ref/heads/" + REF:
            return {"object": {"sha": self.ref}}
        if path == "actions/runs/17/attempts/2/jobs?per_page=100":
            return self.jobs
        if path == "actions/runs/17":
            return self.final
        raise AssertionError("unexpected API path: " + path)


class LookaheadTests(unittest.TestCase):
    def setUp(self):
        self.gh = Github()

    def inspect(self, prior=None):
        return look.inspect(self.gh, R, N, prior)

    def test_unseen_is_not_a_green_proof(self):
        self.assertEqual(self.inspect(), {
            "candidate": {"schema": 1, "pr": N, "repository": R, "base": A,
                          "head": B, "merge": C, "tree": TREE},
            "preview": {"state": "no-run-observed"}, "advisory_only": True})

    def test_completed_requires_exact_simulator_steps_in_this_attempt(self):
        self.gh.with_run()
        result = self.inspect()
        self.assertEqual(result["preview"], {"state": "review-exact-proof", "run": 17, "attempt": 2})
        self.gh.jobs["jobs"][0]["steps"].pop()
        with self.assertRaises(ValueError):
            self.inspect(result)

    def test_queued_failed_and_multiple_are_not_proof(self):
        for status, conclusion, expected in [("in_progress", None, "already-in-flight"),
                                             ("completed", "failure", "no-successful-preview")]:
            self.gh.with_run().run.update(status=status, conclusion=conclusion)
            self.assertEqual(self.inspect()["preview"]["state"], expected)
        self.gh.listing = {"total_count": 3, "workflow_runs": [self.gh.run, self.gh.run]}
        self.assertEqual(self.inspect()["preview"]["state"], "ambiguous-runs")

    def test_recheck_requeries_ignoring_prior_run_advice(self):
        plan = self.inspect()
        plan["preview"] = {"state": "review-exact-proof", "run": 123}
        self.assertEqual(self.inspect(plan)["preview"], {"state": "no-run-observed"})

    def test_any_stale_coordinate_rejected_even_when_tree_matches(self):
        for field, bad in [("repository", "fork/repo"), ("pr", N + 1), ("schema", True),
                           ("tree", A), ("head", A), ("base", B), ("merge", B)]:
            with self.subTest(field=field):
                plan = self.inspect()
                plan["candidate"][field] = bad
                with self.assertRaises(ValueError):
                    self.inspect(plan)

    def test_foreign_fork_draft_conflict_or_wrong_parents_is_not_planned(self):
        for change in (lambda g: g.pr.update(draft=True), lambda g: g.pr.update(state="closed"),
                       lambda g: g.pr.update(mergeable=False), lambda g: g.pr.update(mergeable=None),
                       lambda g: g.pr["head"]["repo"].update(full_name="another/project"),
                       lambda g: g.pr["base"].update(sha=B),
                       lambda g: g.git.update(parents=[{"sha": B}, {"sha": A}])):
            self.gh = Github()
            change(self.gh)
            with self.assertRaises(ValueError):
                self.inspect()
            self.assertFalse(any(p.startswith("actions/") for p in self.gh.calls))

    def test_reject_inconsistent_or_stale_run_views(self):
        for change in (lambda g: g.run.update(head_branch="main"),
                       lambda g: g.run.update(id=-1), lambda g: g.run.update(run_attempt=True),
                       lambda g: g.listing.update(total_count=2), lambda g: g.jobs.update(total_count=101),
                       lambda g: setattr(g, "final", dict(g.run, run_attempt=3)),
                       lambda g: setattr(g, "ref", A)):
            self.gh = Github().with_run()
            change(self.gh)
            with self.assertRaises(ValueError):
                self.inspect()

    def test_job_identity_and_status_must_match_the_exact_successful_attempt(self):
        wrong = dict(run_id=99, head_branch="main", head_sha=A, status="queued")
        for field, value in wrong.items():
            for missing in (False, True):
                with self.subTest(field=field, missing=missing):
                    self.gh = Github().with_run()
                    job = self.gh.jobs["jobs"][0]
                    if missing:
                        del job[field]
                    else:
                        job[field] = value
                    with self.assertRaises(ValueError):
                        self.inspect()

    def test_exact_attempt_endpoint_allows_the_documented_job_without_attempt_field(self):
        self.gh.with_run()
        job = self.gh.jobs["jobs"][0]
        del job["run_attempt"]
        plan = self.inspect()
        self.assertEqual(plan["preview"], {"state": "review-exact-proof", "run": 17, "attempt": 2})
        self.assertIn("actions/runs/17/attempts/2/jobs?per_page=100", self.gh.calls)
        self.assertNotIn("actions/runs/17/jobs?per_page=100", self.gh.calls)
        # The optional job field cannot compensate for an inconsistent run attempt.
        self.gh.final = dict(self.gh.run, run_attempt=3)
        with self.assertRaises(ValueError):
            self.inspect()
        self.gh.final = self.gh.run
        for bad in (1, 3, None, True, "2", 0):
            with self.subTest(bad=bad):
                job["run_attempt"] = bad
                with self.assertRaises(ValueError):
                    self.inspect()

    def test_last_run_read_cannot_change_repository_workflow_or_head(self):
        wrong = dict(event="workflow_dispatch", path=".github/workflows/ios.yml",
                     head_branch="main", head_sha=A,
                     head_repository={"full_name": "unrelated/repository"})
        for field, value in wrong.items():
            with self.subTest(field=field):
                self.gh = Github().with_run()
                self.gh.final = dict(self.gh.run, **{field: value})
                with self.assertRaises(ValueError):
                    self.inspect()

    def test_live_refresh_between_reads_is_not_a_usable_plan(self):
        self.gh.on_info = lambda: self.gh.git.update(tree={"sha": A})
        with self.assertRaises(ValueError):
            self.inspect()

    def test_documented_cli_reads_only_and_outputs_json(self):
        def get(repo, path, method):
            self.assertEqual(method, "GET")
            return self.gh(repo, path)
        prior = None
        for action in ("inspect", "recheck"):
            out = io.StringIO()
            with patch.object(look, "api", get), patch("sys.argv", [
                    "tool", action, "--repo", R, "--pr", str(N)]), patch(
                    "sys.stdin", io.StringIO(json.dumps(prior))), contextlib.redirect_stdout(out):
                look.main()
            prior = json.loads(out.getvalue())
            self.assertEqual(prior["preview"]["state"], "no-run-observed")


if __name__ == "__main__":
    unittest.main()

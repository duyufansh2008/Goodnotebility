import copy
import unittest
from merge_candidate import CONFIRM, STEP, evidence, identity, preview_ref

A, B, C = [x * 40 for x in "abc"]
N, R = 42, "owner/project"
REF = preview_ref(N, C)
PR = {"number": N, "state": "open", "draft": False, "head": {"sha": B, "repo": {"full_name": R}},
      "base": {"ref": "main", "repo": {"full_name": R}}, "mergeable": True, "merge_commit_sha": C}
MERGE = {"sha": C, "parents": [{"sha": A}, {"sha": B}]}
RUN = {"event": "push", "path": ".github/workflows/ios-merge-preview.yml",
       "repository": {"full_name": R}, "head_repository": {"full_name": R},
       "head_branch": REF, "head_sha": C, "status": "completed", "conclusion": "success"}
JOBS = [{"name": "Combined iPad XCTest", "conclusion": "success",
         "steps": [{"name": STEP, "conclusion": "success"}, {"name": CONFIRM, "conclusion": "success"}]}]


class ProofTests(unittest.TestCase):
    def test_combined_not_individual(self):
        self.assertEqual(identity(R, N, PR, A, MERGE), C)
        for main, pr, merge in [
            (B, PR, MERGE), (A, dict(PR, draft=True), MERGE),
            (A, dict(PR, mergeable=None), MERGE),
            (A, dict(PR, head={"sha": C, "repo": {"full_name": R}}), MERGE),
            (A, dict(PR, head={"sha": B, "repo": {"full_name": "fork/project"}}), MERGE),
            (A, PR, dict(MERGE, parents=[{"sha": B}, {"sha": A}])),
        ]:
            with self.subTest(main=main, pr=pr, merge=merge), self.assertRaises(ValueError):
                identity(R, N, pr, main, merge)

    def test_exact_run_and_step(self):
        evidence(RUN, REF, C, JOBS, R)
        for k, v in [("head_sha", A), ("event", "pull_request"),
                     ("path", ".github/workflows/ios.yml"), ("head_branch", "main"),
                     ("status", "in_progress"), ("conclusion", "cancelled")]:
            with self.subTest(k=k), self.assertRaises(ValueError):
                evidence(dict(RUN, **{k: v}), REF, C, JOBS, R)
        for val in ["skipped", "failure", "cancelled"]:
            changed = copy.deepcopy(JOBS)
            changed[0]["steps"][0]["conclusion"] = val
            with self.subTest(val=val), self.assertRaises(ValueError):
                evidence(RUN, REF, C, changed, R)
        # A green test from an old attempt, or a skipped final ref check, is not promotable.
        for remaining in ([JOBS[0]["steps"][0]], [JOBS[0]["steps"][1]], []):
            with self.subTest(remaining=remaining), self.assertRaises(ValueError):
                evidence(RUN, REF, C, [dict(JOBS[0], steps=remaining)], R)
        changed = copy.deepcopy(JOBS)
        changed[0]["steps"][1]["conclusion"] = "skipped"
        with self.assertRaises(ValueError):
            evidence(RUN, REF, C, changed, R)
        with self.assertRaises(ValueError):
            evidence(RUN, REF, C, [], R)


if __name__ == "__main__":
    unittest.main()

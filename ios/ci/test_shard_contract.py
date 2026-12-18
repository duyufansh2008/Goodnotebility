"""Offline routing/evidence fixtures, never an XCTest or measured build result."""
import json
from pathlib import Path
import tempfile
import unittest

import pr_tests
import test_shards as shard


class Shards(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.parts = shard.partition()

    def plan(self, mode="full", groups=None, attempt="1"):
        return shard.make_plan(mode, "a" * 40, "42", attempt, groups, self.parts)

    def test_native_selectors_cover_each_offline_case_once_and_ui_is_intact(self):
        plan = self.plan()
        all_cases = {c for spec in self.parts.values() for c in spec["expected"]}
        flattened = []
        for item in plan["matrix"]["include"]:
            group = item["id"]
            row = plan["shards"][group]
            def selects(case, filters):
                return any(case == f or case.startswith(f + "/") for f in filters)
            # Include the live test in simulated discovery, never in the output.
            live = "MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"
            actual = {c for c in all_cases | {live} if selects(c, row["only"]) and not selects(c, row["skip"])}
            self.assertEqual(actual, set(row["expected"]))
            flattened.extend(row["expected"])
        self.assertEqual(sorted(flattened), sorted(all_cases))
        self.assertEqual(plan["shards"]["ui"]["only"], [pr_tests.UI])
        self.assertEqual(plan["shards"]["integration"]["only"], [pr_tests.UNIT])
        self.assertEqual(shard.canonical(plan), shard.canonical(self.plan()))

    def test_pr_closure_and_smoke_without_double_execution_or_live_ocr(self):
        groups = pr_tests.select(["ios/MilesWrite/Assistant/TutorWeb.swift"])
        changed = self.plan("changed", groups)
        self.assertEqual(changed["mode"], "changed")
        core = {pr_tests.UNIT + "/" + c for c in (shard.CI / "smoke-tests.txt").read_text().splitlines()}
        all_cases = {c for spec in self.parts.values() for c in spec["expected"]}
        expected = {c for c in all_cases if c.rsplit("/", 1)[0] in groups} | core
        actual = [c for spec in changed["shards"].values() for c in spec["only"]]
        self.assertEqual(sorted(actual), sorted(expected))
        for unknown in [None, [], ["MilesWriteTests/NewSharedTests"]]:
            self.assertEqual(self.plan("changed", unknown)["shards"], self.parts)

    @staticmethod
    def record(case):
        target, suite, method = case.split("/")
        return f"Test Case '-[{target}.{suite} {method}]' passed (0.010 seconds)."

    def test_exact_evidence_not_bundle_names_nonzero_totals_or_retries(self):
        plan = self.plan()
        cases = plan["shards"]["core"]["expected"]
        log = [self.record(c) for c in cases]
        summary = dict(result="Passed", passedTests=len(cases), skippedTests=0, failedTests=0)
        proof = shard.receipt(plan, "core", log, summary)
        self.assertEqual(proof["distinctPasses"], len(cases))
        for bad in [[], log[:-1], log[:-1] + log[:1], log + log[:1], ["prefix " + l for l in log],
                    log[:-1] + [log[-1].replace(" passed ", " skipped ")],
                    log + [self.record("MilesWriteUITests/HomeTests/testUnexpected")]]:
            with self.assertRaises(ValueError):
                shard.receipt(plan, "core", bad, summary)
        for patch in [dict(result="Failed"), dict(failedTests=1), dict(skippedTests=1),
                      dict(passedTests=0), dict(passedTests=True)]:
            with self.assertRaises(ValueError):
                shard.receipt(plan, "core", log, {**summary, **patch})

    def test_mixed_missing_extra_duplicate_or_old_attempt_fails_fan_in(self):
        plan = self.plan()
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            for name in plan["shards"]:
                (out / (name + ".json")).write_text(json.dumps(shard.expected_receipt(plan, name)))
            self.assertEqual(shard.verify(plan, out)["shards"], len(plan["shards"]))
            with self.assertRaises(ValueError):
                shard.verify(self.plan(attempt="2"), out)
            (out / "extra.json").write_text("{}")
            with self.assertRaises(ValueError):
                shard.verify(plan, out)
            (out / "extra.json").unlink()
            path = out / "ui.json"
            path.unlink()
            with self.assertRaises(ValueError):
                shard.verify(plan, out)
            path.write_text((out / "core.json").read_text())
            with self.assertRaises(ValueError):
                shard.verify(plan, out)
            path.write_text('{"shard":"core","shard":"ui"}')
            with self.assertRaises(ValueError):
                shard.verify(plan, out)


if __name__ == "__main__":
    unittest.main()

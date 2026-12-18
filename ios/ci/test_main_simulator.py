"""Offline fixtures for the exact-main carrier gate; these are not XCTest."""
import unittest

from main_simulator import check_refs, expected_sha, object_id, validate


MAIN, CARRIER, OTHER, TREE = "1" * 40, "2" * 40, "3" * 40, "4" * 40


class MainSimulatorTests(unittest.TestCase):
    def test_accepts_exact_main_and_empty_carrier(self):
        self.assertEqual(expected_sha(f"refs/heads/ci/test-main/{MAIN}"), MAIN)
        self.assertEqual(object_id(CARRIER), CARRIER)
        check_refs(MAIN, CARRIER, MAIN, CARRIER)
        validate(MAIN, CARRIER, CARRIER, [MAIN], TREE, TREE)

    def test_rejects_malformed_inputs(self):
        for ref in (f"refs/tags/ci/test-main/{MAIN}", "main", f"refs/heads/ci/test-main/{MAIN}/extra",
                    f"refs/heads/ci/test-main/{MAIN};echo nope"):
            with self.subTest(ref=ref), self.assertRaises(ValueError):
                expected_sha(ref)
        with self.assertRaises(ValueError):
            object_id("--upload-pack")

    def test_rejects_untrusted_tree_parents_and_checkout(self):
        for checked, parents, tree in ((OTHER, [MAIN], TREE), (CARRIER, [OTHER], TREE),
                                       (CARRIER, [MAIN, OTHER], TREE), (CARRIER, [MAIN], OTHER),
                                       (CARRIER, [], TREE)):
            with self.subTest(checked=checked, parents=parents, tree=tree), self.assertRaises(ValueError):
                validate(MAIN, CARRIER, checked, parents, tree, TREE)
        with self.assertRaises(ValueError):
            validate(MAIN, MAIN, MAIN, [MAIN], TREE, TREE)

    def test_rejects_main_or_trigger_move(self):
        for current, trigger in ((MAIN, OTHER), (OTHER, CARRIER), (OTHER, OTHER)):
            with self.subTest(current=current, trigger=trigger), self.assertRaises(ValueError):
                check_refs(MAIN, CARRIER, current, trigger)


if __name__ == "__main__":
    unittest.main()

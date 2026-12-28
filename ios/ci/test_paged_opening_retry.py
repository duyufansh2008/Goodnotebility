"""Reference model and static contracts. Only the Swift tests exercise the editor.

See ios/PAGED-OPENING.md for the corresponding BoardTests and their limits.
"""
from pathlib import Path
import re
import unittest

IOS = Path(__file__).resolve().parents[1] / "MilesWrite"
CANVAS = (IOS / "Canvas" / "CanvasController.swift").read_text()
STORE = (IOS / "Storage" / "PagedOpening.swift").read_text()
APP = (IOS / "App" / "MilesWriteApp.swift").read_text()
PRESENTATION = (IOS / "App" / "DeskPresentation.swift").read_text()
CONTROLS = (IOS / "Canvas" / "DeskControls.swift").read_text()
EXTRA_READS = int(re.search(r"struct CompleteReadBudget \{\s*private var retries = (\d+)", STORE)[1])


def open_trace(attempts, retries=EXTRA_READS):
    """Reference model; long-running UI and actual PencilKit remain Apple tests."""
    for attempt, (outcome, receipt, current) in enumerate(attempts, 1):
        if not current:
            return "discard", attempt
        if receipt == "moved" or outcome == "conflict":
            if retries:
                retries -= 1
                continue
            return "retry manually", attempt
        if outcome in ("corrupt", "missing"):
            return "unreadable", attempt
        if outcome == "cancelled":
            return "discard", attempt
        return "install", attempt
    raise AssertionError("fixture did not reach a terminal state")


class OpeningRetryReferenceModel(unittest.TestCase):
    def test_revision_moves_then_stable(self):
        self.assertEqual(open_trace([("ok", "moved", True), ("ok", "stable", True)]), ("install", 2))

    def test_corruption_cannot_be_masked_by_remaining_budget(self):
        for kind in ("corrupt", "missing"):
            with self.subTest(kind=kind):
                self.assertEqual(open_trace([("ok", "moved", True), (kind, "stable", True)]), ("unreadable", 2))

    def test_old_corruption_during_move_allows_evaluating_replacement(self):
        self.assertEqual(open_trace([("corrupt", "moved", True), ("ok", "stable", True)]), ("install", 2))

    def test_contention_has_one_manual_retry_state(self):
        self.assertEqual(open_trace([("ok", "moved", True)] * 6), ("retry manually", 3))
        # A sync first attempt consumes one slot before entering async.
        self.assertEqual(open_trace([("conflict", "stable", True)] * 6, EXTRA_READS - 1), ("retry manually", 2))

    def test_owner_change_or_cancellation_after_retry_cannot_install(self):
        for terminal in (("ok", "stable", False), ("cancelled", "stable", True)):
            self.assertEqual(open_trace([("ok", "moved", True), terminal]), ("discard", 2))


class OpeningRetrySourceContract(unittest.TestCase):
    def test_actual_source_guards_and_handlers_match_contract(self):
        budget = STORE.split("struct CompleteReadBudget", 1)[1].split("static func stableSnapshot", 1)[0]
        self.assertIn("guard error is BoardStore.SaveConflict, retries > 0", budget)
        stable = STORE.split("static func stableSnapshot", 1)[1].split("static func complete", 1)[0]
        self.assertLess(stable.index("let candidate = Result"), stable.index("guard try observe() == revision"))
        self.assertLess(stable.index("guard try observe() == revision"), stable.index("candidate.get()"))
        load = CANVAS.split("while !Task.isCancelled, self?.openingEpoch == epoch", 1)[1]
        load = load.split("private func showOpeningFailure", 1)[0]
        awaited = load.split("try await PagedOpening.Loader.shared.complete(source)", 1)[1]
        before_install = awaited.split("try self.installOpenedBoard", 1)[0]
        self.assertIn("!Task.isCancelled, self.openingEpoch == epoch", before_install)
        self.assertIn("self.openingOwnerGeneration() == owner", before_install)
        self.assertRegex(load, r"if budget.retry\(after: error\) \{\s+self.openingSurface\?\.clearPreview\(\)\s+continue")
        self.assertIn("!requiresReadRetry, !canvas.bounds.isEmpty", CANVAS)
        self.assertIn("error is BoardStore.SaveConflict ? .openingChanged : .unreadable", CANVAS)
        self.assertIn("if board.status == .unreadable, book.store.hasPrevious", CONTROLS)
        self.assertRegex(
            APP,
            r"SingleEditor\s*\{\s*LiveWindow\(\s*account:\s*account,\s*library:\s*library\s*\)"
            r"\s*\{\s*mainDesk\s*\}",
        )
        self.assertIn("if board.canHandleQueuedOpen { load(url) }", PRESENTATION)
        self.assertIn("ready || (!openingReadOnly && status == .unreadable)", CANVAS)


if __name__ == "__main__":
    unittest.main()

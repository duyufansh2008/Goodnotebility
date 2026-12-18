"""Deterministic consent model and source guards; UIKit/PencilKit are not executed."""
from itertools import product
from pathlib import Path
import unittest

SRC = Path(__file__).resolve().parents[1] / "MilesWrite"
GATE = (SRC / "Canvas" / "PagedCanvasGestureGate.swift").read_text()
STORE = (SRC / "Storage" / "NotebookChunkLab.swift").read_text()


def may_handoff(*, same_view, current_scope, cancelled, same_page, active_matches,
                native_unchanged, archive_matches, same_stage, needs_commit, serial_relation):
    return (
        same_view and current_scope and not cancelled and same_page and active_matches
        and native_unchanged and archive_matches and same_stage
        and serial_relation == ("new" if needs_commit else "same")
    )


class Handoff(unittest.TestCase):
    def test_new_head_must_match_exactly_and_keep_native_bytes(self):
        common = dict(same_view=True, current_scope=True, cancelled=False, same_page=True,
                      active_matches=True, native_unchanged=True, archive_matches=True,
                      same_stage=True, needs_commit=True, serial_relation="new")
        self.assertTrue(may_handoff(**common))
        for field in ("same_view", "current_scope", "same_page", "active_matches", "native_unchanged",
                      "archive_matches", "same_stage"):
            self.assertFalse(may_handoff(**(common | {field: False})), field)
        self.assertFalse(may_handoff(**(common | {"cancelled": True})))

    def test_receipt_does_not_skip_a_write_for_a_new_stroke(self):
        default = dict(same_view=True, current_scope=True, cancelled=False, same_page=True,
                       active_matches=True, native_unchanged=True, archive_matches=True,
                       same_stage=True)
        for dirty, relation in product((False, True), ("old", "same", "new")):
            with self.subTest(dirty=dirty, relation=relation):
                self.assertEqual(may_handoff(**default, needs_commit=dirty, serial_relation=relation),
                                 (dirty, relation) in ((False, "same"), (True, "new")))

    def test_actual_gate_never_replaces_native_surface_or_certifies_cancel(self):
        check = GATE.split("func confirmsHandoff", 1)[1].split("func pending", 1)[0]
        for required in ("!explicitCancellation", "seal.surface == surfaceIdentity", "liveScope?() == seal.oldScope",
                         "archive.revision == committed", "verified.active.id == seal.oldScope.page",
                         "isLaterInSameStage", "drawing.dataRepresentation() == seal.nativeBytes",
                         "verified.active.drawing.dataRepresentation() == seal.nativeBytes"):
            self.assertIn(required, check)
        pending = GATE.split("func pending", 1)[1]
        self.assertIn("guard !explicitCancellation else { return .preserveSurface }", pending)
        self.assertNotIn("drawing =", GATE)
        self.assertNotIn("removeFromSuperview", GATE)
        self.assertNotIn("Task.sleep", GATE)

    def test_read_only_format_proves_fresh_original_and_cold_content_and_never_writes(self):
        self.assertIn("head.format == 2 && head.retainedOriginal == revision.source", STORE)
        self.assertIn("if head.format == 2 { _ = try reconstruct(revision.version, db) }", STORE)
        self.assertIn("guard unpacked == bytes", STORE)
        self.assertIn("return WholeRead(bytes: exact, active: active)", STORE)
        self.assertIn("BoardStore.hasPrefix(strokes, original.drawing)", STORE)
        self.assertIn("guard old.format == 1, edits.count", STORE)
        self.assertIn("try manifest(expected.version, db).format != 1", STORE)
        self.assertIn("try manifest(retained.version, db).format == 1", STORE)
        self.assertIn("guard window.allowsStagedWrites, let active", STORE)

    def test_actual_store_reads_one_version_and_binds_physical_copy(self):
        full = STORE.split("func completeHandoff", 1)[1].split("func recover", 1)[0]
        self.assertIn("transaction(db, snapshot: true)", full)
        self.assertIn("receipt.owner == receiptOwner", full)
        self.assertIn("db.revisions(onlyLatest: true).first == receipt.version", full)
        self.assertEqual(full.count("reconstruct("), 1)
        self.assertIn("reconstruct(receipt.version, db, capturing: page)", full)
        self.assertNotIn("readSheet(", full)
        self.assertIn("CompleteArchive(revision: receipt, bytes: sameRead.bytes)", full)
        extraction = STORE.split("throws -> WholeRead", 1)[1].split("struct ResidentSheet", 1)[0]
        self.assertIn("if capture { active = decoded }", extraction)
        self.assertIn("ink.append(.init(ranks: page.ink, items: decoded.drawing.strokes))", extraction)
        self.assertIn("PagedOwnership.restoreOrder", extraction)
        self.assertIn("limit: capture ? 4 * 1024 * 1024 : Int.max", extraction)
        self.assertIn('("MWPagedStageReceipt/1/" + location.path)', STORE)


if __name__ == "__main__":
    unittest.main()

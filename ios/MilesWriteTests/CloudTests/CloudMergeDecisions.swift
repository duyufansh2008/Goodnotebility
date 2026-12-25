import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

extension CloudTests {
    private func base(_ input: Data) throws -> CloudCheckpoint {
        var checkpoint = CloudCheckpoint()
        _ = try CloudArchive.delta(title: "本机", board: input, checkpoint: &checkpoint)
        checkpoint.pending = []
        checkpoint.cursor = "before"
        return checkpoint
    }

    private func incoming(_ input: Data, original: CloudCheckpoint) throws -> CloudPull {
        var second = original
        second.writer = UUID().uuidString.lowercased()
        let batches = try CloudArchive.delta(title: "本机", board: input, checkpoint: &second)
        var archive = CloudArchive()
        for pack in batches.reversed() { try archive.apply(pack) }
        return try archive.incoming(original, cursor: "after")
    }

    func testDisjointSyncKeepsOfflineEditsAndAppliesRemoteDelete() throws {
        let original = try base(textBoard(["a": "old", "b": "old", "c": "remove"]))
        let pull = try incoming(textBoard(["a": "old", "b": "web", "d": "new"]), original: original)
        let local = try textBoard(["a": "offline", "b": "old", "c": "remove"])
        let merge = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: local)
        XCTAssertTrue(merge.conflicts.isEmpty)
        let result = try merge.merged(nil)
        XCTAssertEqual(try texts(result.0), ["a": "offline", "b": "web", "d": "new"])
        XCTAssertEqual(result.1, ["a"])
        XCTAssertEqual(result.2, ["b", "c", "d"])
        XCTAssertEqual(result.0.revision, 2)
    }

    @MainActor
    func testNativeRemoteInstallPreservesCameraAndDoesNotEchoReceivedObjects() throws {
        var scene = Board()
        scene.blocks = [BoardBlock(id: "t", kind: .text, title: "本机", text: "old")]
        scene.center = CGPoint(x: 100, y: 420)
        scene.zoom = 2.5
        let snapshot = try WebBoard.export(scene, visible: .zero)
        let original = try base(snapshot)
        let pull = try incoming(textBoard(["t": "updated"]), original: original)
        let merge = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: snapshot)
        let applied = try merge.apply(to: scene, choice: nil)
        XCTAssertEqual(applied.0.zoom, scene.zoom)
        XCTAssertEqual(applied.0.center, scene.center)
        XCTAssertEqual(applied.0.blocks.first?.text, "updated")
        var checkpoint = applied.2
        XCTAssertEqual(checkpoint.cursor, "after")
        XCTAssertEqual(checkpoint.writer, original.writer)
        let encoded = try WebBoard.export(applied.0, visible: .zero)
        XCTAssertTrue(try CloudArchive.delta(title: applied.1, board: encoded, checkpoint: &checkpoint).isEmpty)
    }

    @MainActor
    func testPageReorderAndConcurrentContentDoNotSilentlyMoveText() throws {
        let a = NotePages.Sheet()
        let b = NotePages.Sheet()
        let pages = NotePages(sheets: [a, b])
        let original = Board(pages: pages)
        let saved = try base(WebBoard.export(original, visible: .zero))
        var edited = original
        var text = BoardBlock(id: "answer", kind: .text, title: "solution", text: "New answer on B")
        text.frame.origin.y = NotePages.pitch + 20
        edited.blocks = [text]
        let edit = try WebBoard.export(edited, visible: .zero)
        for order in [[a, NotePages.Sheet(), b], [b, a], [a]] {
            let reorganized = try XCTUnwrap(pages.reordered(original, into: order))
            let layout = try WebBoard.export(reorganized, visible: .zero)
            for (local, remote) in [(layout, edit), (edit, layout)] {
                let peer = try incoming(remote, original: saved)
                XCTAssertThrowsError(try CloudMerge(pull: peer, base: saved, title: "本机", snapshot: local)) {
                    guard let failure = $0 as? CloudFailure, case .unmappable = failure else {
                        return XCTFail("Unexpected error: \($0)")
                    }
                }
            }
            XCTAssertNoThrow(try CloudMerge(pull: incoming(layout, original: saved),
                                            base: saved, title: "本机", snapshot: WebBoard.export(original, visible: .zero)).merged(nil))
        }
    }

    func testSimultaneousEditRequiresBoundExplicitDecision() throws {
        let original = try base(textBoard(["a": "old"]))
        let pull = try incoming(textBoard(["a": "web"]), original: original)
        let local = try textBoard(["a": "local"])
        let merge = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: local)
        XCTAssertEqual(merge.conflicts, ["a"])
        XCTAssertThrowsError(try merge.merged(nil))
        let keep = merge.decision(preferRemote: false)
        let kept = try merge.merged(keep)
        XCTAssertEqual(try texts(kept.0), ["a": "local"])
        XCTAssertEqual(kept.1, ["a"])
        let applied = try merge.merged(merge.decision(preferRemote: true))
        XCTAssertEqual(try texts(applied.0), ["a": "web"])
        XCTAssertTrue(applied.1.isEmpty)
        let different = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: textBoard(["a": "newer"]))
        XCTAssertThrowsError(try different.merged(keep))
        let later = try incoming(textBoard(["a": "later"]), original: original)
        let stale = try CloudMerge(pull: later, base: original, title: "本机", snapshot: local)
        XCTAssertThrowsError(try stale.merged(keep))
    }

    func testRemoteBoardDeletionStopsQueuedWrites() throws {
        var original = try base(textBoard(["a": "old"]))
        let tombstone = try original.tombstone()
        var archive = CloudArchive()
        try archive.apply(tombstone)
        let pull = try archive.incoming(original, cursor: "deleted")
        XCTAssertTrue(pull.deleted)
        XCTAssertThrowsError(try CloudMerge(pull: pull, base: original, title: "本机", snapshot: textBoard(["a": "offline"])))
        original.pending.insert("a")
        XCTAssertThrowsError(try original.tombstone())
        XCTAssertTrue(try archive.copies().isEmpty)
    }
}

import XCTest
@testable import MilesWrite

// Keep the writer alive past cancellation, like a synchronous file operation.
@MainActor
private final class HeldLessonWriter {
    private var waiting: CheckedContinuation<Void, Never>?

    func hold(_ file: URL, signal: AsyncStream<URL>.Continuation) async {
        await withCheckedContinuation { continuation in
            waiting = continuation
            signal.yield(file)
            signal.finish()
        }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

@MainActor
private final class LessonExportDesk {
    let export = DeskLessonExport()
    var generation: UInt64? = 1
    var shares: [DeskShareSession] = []
    var errors = 0
    var finishes = 0

    func start(_ write: @escaping @Sendable (URL) async throws -> Void,
               notify: AsyncStream<URL>.Continuation? = nil) -> Task<Void, Never>? {
        export.start(name: "Test", owner: { self.generation }, write: write,
                     share: { self.shares.append($0) }, failed: { _ in self.errors += 1 },
                     finished: { self.finishes += 1; notify?.finish() })
    }
}

extension DeskLifetimeTests {
    @MainActor
    func testReturningToSameNotebookCannotReviveLessonOrClearNewExport() async throws {
        let desk = LessonExportDesk()
        let old = HeldLessonWriter(), fresh = HeldLessonWriter()
        let (first, writing) = AsyncStream<URL>.makeStream()
        let (second, ready) = AsyncStream<URL>.makeStream()
        defer {
            desk.export.cancel()
            old.release()
            fresh.release()
            for session in desk.shares { session.discardOwnedDirectory() }
        }

        let retired = try XCTUnwrap(desk.start({ url in
            try Data("draft".utf8).write(to: url)
            await old.hold(url, signal: writing)
        }, notify: writing))
        var files = first.makeAsyncIterator()
        let staged = await files.next()
        let original = try XCTUnwrap(staged)
        desk.generation = nil
        desk.export.cancel()
        XCTAssertTrue(retired.isCancelled)
        XCTAssertEqual(desk.finishes, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))

        desk.generation = 1
        let clip = Recording.Clip(duration: 1, audio: Data(repeating: 123, count: 1024))
        let recording = Recording(clips: [clip], transcript: [.init(time: 0.25, text: "Test")])
        let board = Board(blocks: [.init(kind: .recording, title: "Test", recording: recording)])
        let replacement = try XCTUnwrap(desk.start({ url in
            try ClassroomExport.write(board, name: "Test", to: url)
            await fresh.hold(url, signal: ready)
        }, notify: ready))
        var newFiles = second.makeAsyncIterator()
        let written = await newFiles.next()
        old.release()
        await retired.value
        let current = try XCTUnwrap(written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
        XCTAssertFalse(replacement.isCancelled)
        XCTAssertEqual(desk.finishes, 1)
        XCTAssertTrue(desk.shares.isEmpty)
        XCTAssertNil(desk.start({ _ in XCTFail("An active export owns the desk") }))

        fresh.release()
        await replacement.value
        XCTAssertEqual(desk.errors, 0)
        XCTAssertEqual(desk.finishes, 2)
        XCTAssertEqual(desk.shares.map(\.url), [current])
        let session = try XCTUnwrap(desk.shares.first)
        var active: DeskShareSession? = session
        DeskShareSession.finish(session, active: &active, nativeCompleted: false)
        let html = try String(contentsOf: current, encoding: .utf8)
        XCTAssertTrue(html.contains(clip.audio.base64EncodedString()))
        XCTAssertEqual(board.blocks.first?.recording, recording)
        DeskShareSession.finish(session, active: &active, nativeCompleted: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: current.deletingLastPathComponent().path))
    }

    @MainActor
    func testLessonRechecksOwnerForSuccessAndFailureAndCleansDrafts() async throws {
        let desk = LessonExportDesk()
        defer { for session in desk.shares { session.discardOwnedDirectory() } }
        desk.generation = nil
        XCTAssertNil(desk.start({ _ in XCTFail("A hidden or locked desk cannot start an export") }))
        for (changesOwner, fails) in [(true, false), (true, true), (false, true)] {
            desk.generation = 1
            let writer = HeldLessonWriter()
            let (files, signal) = AsyncStream<URL>.makeStream()
            let task = try XCTUnwrap(desk.start({ url in
                try Data("draft".utf8).write(to: url)
                await writer.hold(url, signal: signal)
                if fails { throw DocumentError.invalid }
            }, notify: signal))
            var iterator = files.makeAsyncIterator()
            let staged = await iterator.next()
            if changesOwner { desk.generation = 2 }
            writer.release()
            await task.value
            let file = try XCTUnwrap(staged)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
            XCTAssertTrue(desk.shares.isEmpty)
            XCTAssertEqual(desk.errors, changesOwner ? 0 : 1)
        }
        XCTAssertEqual(desk.finishes, 3)
    }
}

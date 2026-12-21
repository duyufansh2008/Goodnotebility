import XCTest
import Foundation
import PencilKit
@testable import MilesWrite

final class NativeServicesTests: XCTestCase {
    @MainActor
    func testNotebookWindowSharingRequiresSameRouteAndExactSavedPair() throws {
        let id = UUID()
        func route(_ scope: String) throws -> NotebookReferenceRoute {
            let data = try JSONEncoder().encode(["notebook": id.uuidString, "scope": scope])
            return try JSONDecoder().decode(NotebookReferenceRoute.self, from: data)
        }
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        let store = BoardStore(url: location.appendingPathComponent("a.mwpk"), bookID: id)
        let saved = Board(blocks: [BoardBlock(kind: .text, text: "first")])
        _ = try store.save(saved)
        let files = try store.journalFiles()
        let key = try NotebookWindowWorkset.Key(route: route("session-a"), url: store.url, files: files)
        let cache = NotebookWindowWorkset()
        cache.offer(saved, key: key)
        XCTAssertEqual(cache.saved(key)?.blocks.first?.text, "first")
        XCTAssertNil(cache.saved(.init(route: try route("session-b"), url: store.url, files: files)))
        try Data("different suffix".utf8).write(to: store.url.appendingPathExtension("ink"), options: .atomic)
        XCTAssertNil(cache.saved(.init(route: key.route, url: store.url, files: try store.journalFiles())))
        var edited = saved
        edited.blocks[0].text = "not committed"
        XCTAssertEqual(cache.saved(key)?.blocks.first?.text, "first")
        cache.dropSeed(at: store.url)
        XCTAssertNil(cache.saved(key))
        cache.offer(edited, key: key)
        let epoch = cache.epoch
        cache.reset()
        XCTAssertNotEqual(epoch, cache.epoch)
        XCTAssertNil(cache.saved(key))
        XCTAssertFalse(NotebookWindowWorkset.eligible(Board(blocks: [BoardBlock(kind: .recording)]), files: files))
    }

    @MainActor
    func testNotebookWindowConcurrentReadersShareOneCancelableLease() async throws {
        let id = UUID()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = Library(root: directory)
        let account = CloudAccount()
        let route = NotebookReferenceRoute(id, library: library, account: account)
        let key = NotebookWindowWorkset.Key(route: route, url: URL(fileURLWithPath: "/fixture/win.mwpk"),
                                            files: .init(base: nil, suffix: nil))
        let cache = NotebookWindowWorkset()
        let original = cache.acquire(key) { (Board(), nil) }
        let sibling = cache.acquire(key) { throw CocoaError(.fileReadCorruptFile) }
        XCTAssertTrue(original.read === sibling.read)
        cache.release(original)
        XCTAssertFalse(sibling.read.task.isCancelled)
        let result = try await sibling.read.task.value
        XCTAssertNotNil(result.board)
        cache.release(original) // Cancellation and deferred cleanup can both run.
        XCTAssertFalse(sibling.read.task.isCancelled)
        cache.release(sibling)
        XCTAssertTrue(sibling.read.task.isCancelled)
        let next = cache.acquire(key) { (Board(), nil) }
        XCTAssertFalse(next.read === sibling.read)
        cache.reset()
        XCTAssertTrue(next.read.task.isCancelled)
        cache.release(next)
    }

    @MainActor
    func testNotebookWindowOverlappingReadsRevokeOnlyTheirOwnLeases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = Library(root: root), account = CloudAccount()
        let a = Notebook(id: UUID(), name: "A", filename: "a.mwpk", directory: root)
        let b = Notebook(id: UUID(), name: "B", filename: "b.mwpk", directory: root)
        let routeA = NotebookReferenceRoute(a.id, library: library, account: account)
        let routeB = NotebookReferenceRoute(b.id, library: library, account: account)
        try Data([1]).write(to: a.store.url)
        try Data([2]).write(to: b.store.url)
        let keyA = try NotebookWindowWorkset.Key(route: routeA, url: a.store.url, files: a.store.journalFiles())
        let keyB = try NotebookWindowWorkset.Key(route: routeB, url: b.store.url, files: b.store.journalFiles())
        try Data([3]).write(to: b.store.url.appendingPathExtension("ink"))
        let changedB = try NotebookWindowWorkset.Key(route: routeB, url: b.store.url, files: b.store.journalFiles())
        let cache = NotebookWindowWorkset()
        let other = cache.acquire(keyA) { (nil, nil) }
        let old = cache.acquire(keyB) { (nil, nil) }
        let first = cache.acquire(changedB) { (nil, nil) }
        let peer = cache.acquire(changedB) { (nil, nil) }
        XCTAssertFalse(other.read === old.read)
        XCTAssertFalse(old.read === first.read)
        XCTAssertTrue(first.read === peer.read)

        cache.release(first)
        XCTAssertFalse(cache.isCurrent(first))
        XCTAssertTrue(cache.isCurrent(peer))
        cache.prune([a])
        XCTAssertTrue(cache.isCurrent(other))
        XCTAssertFalse(cache.isCurrent(old))
        XCTAssertFalse(cache.isCurrent(peer))

        let reopened = cache.acquire(changedB) { (nil, nil) }
        cache.release(peer) // A late callback from before archive cannot evict the replacement.
        XCTAssertFalse(peer.read === reopened.read)
        XCTAssertTrue(cache.isCurrent(reopened))
        cache.reset()
        XCTAssertFalse(cache.isCurrent(other))
        XCTAssertFalse(cache.isCurrent(reopened))
    }

    func relayRequestBody(_ req: URLRequest) throws -> TutorJSON {
        let data = try XCTUnwrap(req.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? TutorJSON)
    }

    func assertRelayOmitsPrivateFields(_ body: TutorJSON, file: StaticString = #filePath, line: UInt = #line) {
        for key in ["messages", "history", "canvas", "attachments", "images", "user", "metadata", "previous_response_id"] {
            XCTAssertNil(body[key], file: file, line: line)
        }
        XCTAssertEqual(body["store"] as? Bool, false, file: file, line: line)
    }

    func relayFixture(search: Bool, annotations: Bool) -> Data {
        let citation = ["type": "url_citation", "url": "https://www.hko.gov.hk/example", "title": "Public notice"]
        let text: TutorJSON = ["type": "output_text", "text": "A reply.", "annotations": annotations ? [citation] : []]
        let message: TutorJSON = ["type": "message", "role": "assistant", "content": [text]]
        let call: TutorJSON = ["type": "web_search_call", "status": "completed", "action": ["type": "search"]]
        return (try? JSONSerialization.data(withJSONObject: ["status": "completed", "output": search ? [call, message] : [message]])) ?? Data()
    }

    func testScopeBalanceOnFailureAndRefusedAccess() {
        let url = URL(fileURLWithPath: "/fixture")
        var finishes = 0
        XCTAssertThrowsError(try NotebookBackup.withGrant(url, start: { _ in false }, stop: { _ in finishes += 1 }) {
            XCTFail("Unscoped access")
        })
        XCTAssertEqual(finishes, 0)
        XCTAssertThrowsError(try NotebookBackup.withGrant(url, start: { _ in true }, stop: { _ in finishes += 1 }) { () throws -> Void in
            throw DocumentError.invalid
        })
        XCTAssertEqual(finishes, 1)
    }

    @MainActor
    func testFileBackupRoundTripNeverOverwritesAndRestoresAnIndependentBook() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root.appendingPathComponent("Library", isDirectory: true))
        let old = library.current
        var note = Recording()
        let audio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 7, count: 256)
        note.clips = [.init(duration: 1, audio: audio)]
        var board = Board.notebook()
        board.blocks = [BoardBlock(kind: .recording, recording: note), BoardBlock(kind: .text, text: "portable")]
        let path = (0...3).map { i in
            PKStrokePoint(location: CGPoint(x: 4096 + i, y: 4096), timeOffset: Double(i) / 60,
                          size: CGSize(width: 2, height: 2), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        board.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .blue),
            path: PKStrokePath(controlPoints: path, creationDate: Date()))])
        try old.store.save(board)
        let archive = try NotebookBackup.archive(try old.store.load())
        let date = Date(timeIntervalSince1970: 100), id = UUID()
        let url = try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: id)
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertThrowsError(try NotebookBackup.write(Data([0]), to: root, title: "../Test/📓", date: date, id: id))
        XCTAssertEqual(try Data(contentsOf: url), archive)
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let retryID = UUID()
        XCTAssertThrowsError(try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: retryID,
            stageWrite: { data, stage in
                try data.prefix(data.count / 2).write(to: stage)
                throw CocoaError(.fileWriteOutOfSpace)
            })) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: url), archive)
        let second = try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: retryID)
        let retried = try NotebookBackup.read(second)
        XCTAssertEqual(retried.blocks.first?.recording, note)
        XCTAssertEqual(retried.blocks.last?.text, "portable")
        XCTAssertEqual(retried.drawing.strokes.first?.path.count, path.count)
        XCTAssertEqual(retried.pages, board.pages)
        XCTAssertNotEqual(url, second)
        let restored = try NotebookBackup.read(url)
        XCTAssertEqual(restored.blocks.first?.recording?.clips.first?.audio, audio)
        XCTAssertEqual(restored.pages, board.pages)
        try library.create(restored, title: "Restored")
        XCTAssertNotEqual(library.current.id, old.id)
        XCTAssertEqual(try library.current.store.load().blocks.first?.recording, note)
        XCTAssertEqual(try old.store.load().blocks.first?.recording, note)
        let corrupt = root.appendingPathComponent("bad.mwpk")
        try Data(archive.prefix(16)).write(to: corrupt)
        XCTAssertThrowsError(try NotebookBackup.read(corrupt))
        XCTAssertThrowsError(try NotebookBackup.read(old.store.url)) // refers to a private audio sidecar
        XCTAssertEqual(library.books.count, 2)
    }
}

extension NativeServicesTests {
    @MainActor
    func testRecordingSubtitleExportHandlesLegacyCueOrderWithoutEditingTranscript() async throws {
        func exported(_ value: Recording, _ ext: String) async throws -> String {
            let url = try await VoiceFiles.export(value, ext: ext)
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let clip = Recording.Clip(duration: 10, audio: Data([0, 0, 0, 16] + Array("ftypM4A 0000".utf8)))
        var note = Recording(clips: [clip])
        note.transcript = [
            .init(time: 4, text: "late"), .init(time: 1, text: "raw", edited: "edited"),
            .init(time: 1, text: "same"), .init(time: 1.0004, text: "near"),
            .init(time: 10, text: "at end")
        ]
        let original = note.transcript
        XCTAssertTrue(note.valid)
        let srt = try await exported(note, "srt")
        XCTAssertEqual(srt, "1\n00:00:01,000 --> 00:00:04,000\nedited\nsame\nnear\n\n2\n00:00:04,000 --> 00:00:09,999\nlate\n\n3\n00:00:09,999 --> 00:00:10,000\nat end\n")
        let txt = try await exported(note, "txt")
        let md = try await exported(note, "md")
        XCTAssertTrue(txt.hasPrefix("00:04  late\n00:01  edited"))
        XCTAssertTrue(md.hasPrefix("**00:04**  late\n\n**00:01**  edited"))
        XCTAssertEqual(note.transcript, original)

        note.clips = [.init(duration: 0.0005, audio: clip.audio)]
        note.transcript = [.init(time: 0, text: "start"), .init(time: 0.0005, text: "end")]
        let short = try await exported(note, "srt")
        XCTAssertEqual(short, "1\n00:00:00,000 --> 00:00:00,001\nstart\nend\n")
        note.transcript = []
        let empty = try await exported(note, "srt")
        XCTAssertEqual(empty, "")
    }
}

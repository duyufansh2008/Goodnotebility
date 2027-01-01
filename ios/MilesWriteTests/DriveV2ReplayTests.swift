import Foundation
import XCTest
@testable import MilesWrite

final class DriveV2ReplayTests: XCTestCase {
    typealias Lab = DriveV2Lab
    private func withRoot(_ action: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try action(root)
    }
    private func apply(_ packet: Lab.Packet, to db: DriveV2Replay) throws -> Data {
        try db.begin(packet.descriptor, expectedRevision: packet.revision)
        for id in try db.missing(for: packet.revision) {
            try db.stage(try XCTUnwrap(packet.payloads[id]), chunk: id, for: packet.revision)
        }
        return try db.finish(packet.revision)
    }

    func testStagingRequiresSupportedScopedImmutableLinkAndUnambiguousIDs() throws {
        let scope = try Lab.Scope(subject: "fake-owner", book: UUID())
        let packet = try Lab.Packet(snapshot: Data(repeating: 7, count: Lab.chunkSize * 2), scope: scope)
        func link(_ version: Int, _ next: String, _ ids: [String]) -> DriveV2Staging.Link {
            .init(wire: version, owner: scope.owner, book: scope.book, successor: next,
                  descriptor: packet.descriptor, files: ids)
        }
        let oldBytes = try JSONEncoder().encode(link(2, "next", ["one", "one"]))
        XCTAssertNil((try JSONSerialization.jsonObject(with: oldBytes) as? [String: Any])?["title"])
        let legacy = try JSONDecoder().decode(DriveV2Staging.Link.self, from: oldBytes)
        XCTAssertNil(legacy.title)
        XCTAssertNoThrow(try legacy.validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(3, "next", ["one", "one"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "here", ["one", "one"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "next", ["one", "two"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "next", ["next", "next"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "../other", ["one", "one"]).validate(in: scope, occupied: "here"))
        let another = try Lab.Scope(subject: "other-owner", book: scope.book)
        XCTAssertThrowsError(try link(2, "next", ["one", "one"]).validate(in: another, occupied: "here"))
    }

    func testDriveNameUsesOnePortableUnicodeRepresentation() {
        XCTAssertEqual(Array(DriveV2Staging.label("Cafe\u{301}").utf8), Array("Café".utf8))
        XCTAssertEqual(DriveV2Staging.label(String(repeating: "笔", count: 23) + "📔x"),
                       String(repeating: "笔", count: 23))
        XCTAssertEqual(DriveV2Staging.label(String(repeating: "a", count: 72) + "!").utf8.count, 72)
    }

    func testStagingRetryReusesFirstDurablePlanAndIsNotABackupReceipt() throws {
        let scope = try Lab.Scope(subject: "fixture", book: UUID())
        let key = Lab.digest(Data("reserved slot + parent + candidate".utf8))
        let first = Data("first-generated-ids".utf8)
        try withRoot { root in
            do {
                let store = try DriveV2Replay(scope: scope, privateRoot: root)
                XCTAssertNil(try store.outbound(key: key, candidate: nil))
                XCTAssertEqual(try store.outbound(key: key, candidate: first), first)
            }
            let reopened = try DriveV2Replay(scope: scope, privateRoot: root)
            XCTAssertEqual(try reopened.outbound(key: key, candidate: Data("different".utf8)), first)
            XCTAssertThrowsError(try reopened.finish(key))
        }
    }

    func testGoldenFramingAndUnsupportedInputs() throws {
        let book = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let scope = try Lab.Scope(subject: "sample", book: book)
        let packet = try Lab.Packet(snapshot: Data("abc".utf8), scope: scope)
        XCTAssertEqual(packet.descriptor.count, 142)
        XCTAssertEqual(packet.revision.map { String(format: "%02x", $0) }.joined(),
                       "48125a12d8d14c96dfdb85cbe1f99c3f36d95b6c6ed8fd08a416249139ccbbff")
        try withRoot { root in
            let db = try DriveV2Replay(scope: scope, privateRoot: root)
            var unknown = packet.descriptor
            unknown[4] = 3
            for bad in [unknown, Data(packet.descriptor.dropLast()), packet.descriptor + Data([0])] {
                XCTAssertThrowsError(try db.begin(bad, expectedRevision: Lab.digest(bad)))
            }
            XCTAssertThrowsError(try db.begin(packet.descriptor, expectedRevision: Data(repeating: 0, count: 32)))
            XCTAssertThrowsError(try Lab.Packet(snapshot: Data(), scope: scope))
            XCTAssertThrowsError(try Lab.Packet(snapshot: Data([1]), scope: scope, parent: Data([1])))
        }
    }

    func testInterruptedReplayOnlyNeedsMissingUniqueChunksAfterReopen() throws {
        let scope = try Lab.Scope(subject: "fixture-A", book: UUID())
        let a = Data(repeating: 11, count: Lab.chunkSize), b = Data([22])
        let snapshot = a + a + b
        let packet = try Lab.Packet(snapshot: snapshot, scope: scope)
        let aid = Lab.digest(a), bid = Lab.digest(b)
        try withRoot { root in
            do {
                let db = try DriveV2Replay(scope: scope, privateRoot: root)
                try db.begin(packet.descriptor, expectedRevision: packet.revision)
                XCTAssertEqual(try db.missing(for: packet.revision), [aid, bid])
                try db.stage(a, chunk: aid, for: packet.revision)
                try db.stage(a, chunk: aid, for: packet.revision)
                XCTAssertThrowsError(try db.stage(Data([23]), chunk: bid, for: packet.revision))
                XCTAssertThrowsError(try db.finish(packet.revision))
            }
            let db = try DriveV2Replay(scope: scope, privateRoot: root)
            try db.begin(packet.descriptor, expectedRevision: packet.revision)
            XCTAssertEqual(try db.missing(for: packet.revision), [bid])
            XCTAssertEqual(try apply(packet, to: db), snapshot)
            XCTAssertEqual(try apply(packet, to: db), snapshot)
            XCTAssertEqual(try db.missing(for: packet.revision), [])
        }
    }

    func testScopeIsolationBodyIntegrityAndSiblings() throws {
        let book = UUID()
        let scope = try Lab.Scope(subject: "A", book: book)
        let prefix = Data(repeating: 5, count: Lab.chunkSize)
        let base = try Lab.Packet(snapshot: prefix + Data([0]), scope: scope)
        let lhs = try Lab.Packet(snapshot: prefix + Data([1]), scope: scope, parent: base.revision)
        let rhs = try Lab.Packet(snapshot: prefix + Data([2]), scope: scope, parent: base.revision)
        try withRoot { root in
            let db = try DriveV2Replay(scope: scope, privateRoot: root)
            XCTAssertThrowsError(try db.begin(lhs.descriptor, expectedRevision: lhs.revision))
            _ = try apply(base, to: db)
            try db.begin(lhs.descriptor, expectedRevision: lhs.revision)
            XCTAssertEqual(try db.missing(for: lhs.revision), [Lab.digest(Data([1]))])
            XCTAssertThrowsError(try db.compare(lhs.revision, with: base.revision))
            _ = try apply(lhs, to: db)
            _ = try apply(rhs, to: db)
            XCTAssertEqual(try db.compare(lhs.revision, with: lhs.revision), .identical)
            XCTAssertEqual(try db.compare(lhs.revision, with: base.revision), .directChild)
            XCTAssertEqual(try db.compare(lhs.revision, with: rhs.revision), .keepBoth)
            XCTAssertEqual(try db.finish(lhs.revision), prefix + Data([1]))
            XCTAssertEqual(try db.finish(rhs.revision), prefix + Data([2]))

            var invalid = base.descriptor
            // 5-byte header + 68-byte scope + 1-byte root flag + 4-byte size.
            invalid[78] ^= 1
            let invalidID = Lab.digest(invalid)
            try db.begin(invalid, expectedRevision: invalidID)
            XCTAssertEqual(try db.missing(for: invalidID), [])
            XCTAssertThrowsError(try db.finish(invalidID))
            XCTAssertThrowsError(try db.compare(invalidID, with: base.revision))

            for other in [try Lab.Scope(subject: "B", book: book), try Lab.Scope(subject: "A", book: UUID())] {
                let isolated = try DriveV2Replay(scope: other, privateRoot: root)
                XCTAssertThrowsError(try isolated.begin(base.descriptor, expectedRevision: base.revision))
                XCTAssertThrowsError(try isolated.finish(base.revision))
            }
        }
    }
}

extension DriveV2ReplayTests {
    /// Exercise the real request builder, response reader, DB and reassembly against
    /// an isolated URLProtocol. No test request can escape to Google.
    @MainActor
    func testPortableBackupFixtureResumesRestoresAndPreservesWinningCommit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = Library(root: dir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveV2ProviderFixture.self]
        let account = CloudAccount(configuration: config, stateDirectory: dir)
        DriveV2ProviderFixture.reset()
        defer {
            account.session.invalidateAndCancel()
            DriveV2ProviderFixture.reset()
            try? FileManager.default.removeItem(at: dir)
        }
        account.configureSync(id: library.current.id, title: "fixture", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "not-a-password")
        let local = library.current
        account.configureSync(id: local.id, title: "fixture", library: library, save: { true }) { Data() }
        let wire = DriveV2Staging(drive: try await account.driveClient(interactive: false))
        let book = UUID(), state = dir.appendingPathComponent("state")
        let bytes = Data(repeating: 3, count: Lab.chunkSize) + Data([1])
        DriveV2ProviderFixture.interruptSecondPart()
        do {
            _ = try await wire.backup(bytes, book: book, title: "Fixture", privateRoot: state)
            XCTFail("The fixture must interrupt")
        } catch DriveV2Staging.Failure.unavailable {}
        let firstList = try await wire.entries()
        XCTAssertTrue(firstList.entries.isEmpty)
        XCTAssertEqual(DriveV2ProviderFixture.createdParts(), 1)
        let pin = try await wire.backup(bytes, book: book, title: "Fixture", privateRoot: state)
        XCTAssertEqual(DriveV2ProviderFixture.createdParts(), 2)
        let list = try await wire.entries()
        let entry = try XCTUnwrap(list.entries.first)
        XCTAssertEqual(entry.pin, pin)
        let restored = try await wire.restore(entry)
        XCTAssertEqual(restored, bytes)
        // A durable unfinished plan for this *same parent and bytes* under
        // another title must not win the retry. Renaming uploads no new chunks.
        DriveV2ProviderFixture.interruptNextCommit()
        do {
            _ = try await wire.backup(bytes, book: book, title: "Not committed", privateRoot: state)
            XCTFail("Expected an interrupted rename")
        } catch DriveV2Staging.Failure.unavailable {}
        let renamed = try await wire.backup(bytes, book: book, title: "Renamed", privateRoot: state)
        XCTAssertNotEqual(renamed, pin)
        XCTAssertEqual(DriveV2ProviderFixture.createdParts(), 2)
        let names = try await wire.entries()
        XCTAssertEqual(names.entries.map(\.title), ["Renamed", "Fixture"])
        let newEntry = try XCTUnwrap(names.entries.first)
        let newData = try await wire.restore(newEntry)
        let oldData = try await wire.restore(entry)
        XCTAssertEqual(newData, bytes); XCTAssertEqual(oldData, bytes)
        let same = try await wire.backup(bytes, book: book, title: "Renamed", privateRoot: state)
        XCTAssertEqual(same, renamed)
        // Same bytes returned by a metadata-only competing writer must not be
        // mistaken for the intended title, even on an explicit 409.
        DriveV2ProviderFixture.wrongTitleOnNextCommit()
        do {
            _ = try await wire.backup(bytes, book: book, title: "Third", privateRoot: state)
            XCTFail("A mislabeled commit was acknowledged")
        } catch DriveV2Staging.Failure.conflict {}
        let invalidList = try await wire.entries()
        let badEntry = try XCTUnwrap(invalidList.entries.first)
        do {
            _ = try await wire.restore(badEntry)
            XCTFail("A misleading title was used for restore")
        } catch DriveV2Staging.Failure.invalid {}
        DriveV2ProviderFixture.removeInjectedConflict(badEntry.pin.id)
        DriveV2ProviderFixture.conflictOnNextCommit()
        do {
            _ = try await wire.backup(bytes.dropLast() + Data([2]), book: book, title: "Fixture", privateRoot: state)
            XCTFail("A conflicting commit was acknowledged")
        } catch DriveV2Staging.Failure.conflict {}
        let original = try await wire.restore(entry)
        XCTAssertEqual(original, bytes)
        DriveV2ProviderFixture.damagePartDownload()
        do {
            _ = try await wire.restore(entry)
            XCTFail("A corrupt block was restored")
        } catch DriveV2Staging.Failure.invalid {}
    }
}

extension DriveV2ReplayTests {
    func testDriveCopyTitleKeepsTheSourceNameAndTheCopyMarkerInTheLibraryLimit() {
        let suffix = String(localized: "（Drive 副本）", table: "Backup")
        let pin = DriveV2Staging.Pin(id: "fixture", digest: Data())
        func entry(_ title: String) -> DriveV2Staging.Entry {
            .init(pin: pin, book: UUID(), title: title, date: Date(timeIntervalSince1970: 100))
        }
        let normal = entry("Class notes")
        XCTAssertEqual(normal.displayTitle, normal.title)
        XCTAssertEqual(normal.restoredCopyTitle, normal.title + suffix)
        let unnamed = entry("")
        XCTAssertEqual(unnamed.displayTitle, String(localized: "笔记备份"))
        XCTAssertEqual(unnamed.restoredCopyTitle, unnamed.displayTitle + suffix)
        let long = entry(String(repeating: "📒", count: 110))
        XCTAssertEqual(long.restoredCopyTitle.count, 100)
        XCTAssertTrue(long.restoredCopyTitle.hasSuffix(suffix))
        XCTAssertEqual(long.title.count, 110)
    }

    @MainActor
    func testListedDriveBackupRestoresASeparateNamedNotebookWithoutChangingTheSource() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = Library(root: dir)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [DriveV2ProviderFixture.self]
        let account = CloudAccount(configuration: config, stateDirectory: dir)
        DriveV2ProviderFixture.reset()
        defer {
            account.session.invalidateAndCancel()
            DriveV2ProviderFixture.reset()
            try? FileManager.default.removeItem(at: dir)
        }
        account.configureSync(id: library.current.id, title: "fixture", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "not-a-password")
        try library.rename("Class notes")
        let original = library.current
        let originalBoard = Board(blocks: [BoardBlock(kind: .text, text: "Today's newer lesson")])
        try original.store.save(originalBoard)
        let originalBytes = try Data(contentsOf: original.store.url)
        account.configureSync(id: original.id, title: original.name, library: library, save: { true }) { Data() }
        let wire = DriveV2Staging(drive: try await account.driveClient(interactive: false))
        let archive = try NotebookBackup.archive(Board(blocks: [BoardBlock(kind: .text, text: "Yesterday's lesson")]))
        let pin = try await wire.backup(archive, book: original.id, title: original.name,
                                        privateRoot: dir.appendingPathComponent("state"))
        let entries = try await wire.entries()
        let entry = try XCTUnwrap(entries.entries.first)
        XCTAssertEqual(entry.pin, pin)
        XCTAssertEqual(entry.book, original.id)
        XCTAssertEqual(entry.displayTitle, original.name)
        let parts = DriveV2ProviderFixture.createdParts()

        // Follow the actual list and restore path; the local install uses the
        // same display-derived title and Library.create as WritingDesk.create.
        let bytes = try await wire.restore(entry)
        XCTAssertEqual(bytes, archive)
        let decoded = try BoardStore.readBackup(bytes)
        #if DEBUG
        library.beforeIndexWrite = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        defer { library.beforeIndexWrite = nil }
        XCTAssertThrowsError(try library.create(decoded, title: entry.restoredCopyTitle))
        XCTAssertEqual(library.current.id, original.id)
        XCTAssertEqual(library.books.map(\.id), [original.id])
        XCTAssertEqual(try Library.index(at: original.directory).map(\.id), [original.id])
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        library.beforeIndexWrite = nil
        #endif

        // The actual copy opens, with a distinct title and identifier. The
        // current original and its stored data are not replaced by the backup.
        try library.create(decoded, title: entry.restoredCopyTitle)
        let copy = library.current
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(copy.name, entry.restoredCopyTitle)
        XCTAssertNotEqual(copy.name, original.name)
        XCTAssertEqual(library.books.count, 2)
        XCTAssertEqual(library.books.first(where: { $0.id == original.id })?.name, original.name)
        XCTAssertEqual(try copy.store.load().blocks.first?.text, "Yesterday's lesson")
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        XCTAssertEqual(try Library.index(at: original.directory).first?.id, copy.id)

        let firstCopyBytes = try Data(contentsOf: copy.store.url)
        let restoredAgain = try await wire.restore(entry)
        try library.create(BoardStore.readBackup(restoredAgain), title: entry.restoredCopyTitle)
        XCTAssertNotEqual(library.current.id, copy.id)
        XCTAssertNotEqual(library.current.id, original.id)
        XCTAssertEqual(library.books.count, 3)
        XCTAssertEqual(try Data(contentsOf: copy.store.url), firstCopyBytes)
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        let after = try await wire.entries()
        XCTAssertEqual(after.entries.map(\.pin), [pin], "Restoring does not modify the cloud history")
        XCTAssertEqual(DriveV2ProviderFixture.createdParts(), parts)

        // A broken download cannot reach local creation or create an empty copy.
        let existing = library.books
        DriveV2ProviderFixture.damagePartDownload()
        do {
            let rejected = try await wire.restore(entry)
            try library.create(BoardStore.readBackup(rejected), title: entry.restoredCopyTitle)
            XCTFail("A corrupt download must never create a local notebook")
        } catch DriveV2Staging.Failure.invalid {}
        XCTAssertEqual(library.books, existing)
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
    }
}

private final class DriveV2ProviderFixture: URLProtocol, @unchecked Sendable {
    private struct Object: Sendable {
        let name: String
        // Freeze untyped Foundation JSON at ingestion; no mutable objects cross the lock.
        let headerJSON: Data
        let bytes: Data
        let created: Int
    }

    private struct State: Sendable {
        var objects: [String: Object] = [:]
        var next = 0, parts = 0
        var interrupt = false, conflict = false, damage = false
        var failCommit = false, wrongTitle = false
    }

    private static let owner = "drive-v2-fixture"
    private static let fixture = LockedDriveFixtureState(State())

    static func reset() { fixture.withLock { $0 = State() } }
    static func interruptSecondPart() { fixture.withLock { $0.interrupt = true } }
    static func interruptNextCommit() { fixture.withLock { $0.failCommit = true } }
    static func wrongTitleOnNextCommit() { fixture.withLock { $0.wrongTitle = true } }
    static func removeInjectedConflict(_ id: String) { fixture.withLock { $0.objects[id] = nil } }
    static func conflictOnNextCommit() { fixture.withLock { $0.conflict = true } }
    static func damagePartDownload() { fixture.withLock { $0.damage = true } }
    static func createdParts() -> Int { fixture.withLock { $0.parts } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = self.request
        let answer = Self.fixture.withLock { Self.reply(request, state: &$0) }
        guard let url = request.url, let (status, bytes) = answer,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Length": String(bytes.count)])
        else { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func json(_ map: [String: Any], status: Int = 200) -> (Int, Data)? {
        guard let bytes = try? JSONSerialization.data(withJSONObject: map) else { return nil }
        return (status, bytes)
    }
    private static func reply(_ request: URLRequest, state: inout State) -> (Int, Data)? {
        guard let url = request.url else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func arg(_ key: String) -> String? { query.first(where: { $0.name == key })?.value }
        switch url.path {
        case "/write/api/admin-session":
            return json(["subject": owner, "drive": true, "role": "user", "expires": 4_000_000_000_000])
        case "/write/api/session": return json([:])
        case "/write/api/drive-token":
            return json(["subject": owner, "token": "fixture", "expires": 4_000_000_000_000])
        default: break
        }
        guard url.host == "www.googleapis.com", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture"
        else { return nil }
        switch (request.httpMethod ?? "", url.path) {
        case ("GET", "/drive/v3/files/generateIds"):
            guard arg("space") == "appDataFolder", let n = Int(arg("count") ?? ""), (1...65).contains(n) else { return nil }
            let start = state.next; state.next += n
            return json(["space": "appDataFolder", "ids": (start..<state.next).map { "test\($0)" }])
        case ("GET", "/drive/v3/files"):
            guard arg("spaces") == "appDataFolder", let q = arg("q"), q.contains("mw-v2-commit") else { return nil }
            let values = state.objects.values.filter { $0.name == "mw-v2-commit" }.sorted {
                $0.created > $1.created
            }
            let page = values.prefix(Int(arg("pageSize") ?? "") ?? 30)
            guard let files = try? page.map({ try JSONSerialization.jsonObject(with: $0.headerJSON) }) else { return nil }
            return json(["files": files])
        case ("POST", "/upload/drive/v3/files"):
            guard arg("uploadType") == "multipart", let type = request.value(forHTTPHeaderField: "Content-Type"),
                  let boundary = type.components(separatedBy: "boundary=").last,
                  let (meta, bytes) = multipart(request, boundary: boundary),
                  let id = meta["id"] as? String, let name = meta["name"] as? String,
                  meta["parents"] as? [String] == ["appDataFolder"] else { return nil }
            if state.objects[id] != nil { return json([:], status: 409) }
            if name == "mw-v2-part", state.interrupt, state.parts == 1 {
                state.interrupt = false; return json([:], status: 503)
            }
            var headers = meta
            headers["sha256Checksum"] = DriveV2Lab.digest(bytes).map { String(format: "%02x", $0) }.joined()
            headers["spaces"] = ["appDataFolder"]; headers["trashed"] = false
            headers["size"] = String(bytes.count); headers["createdTime"] = "2026-01-01T00:00:00.000Z"
            if state.failCommit && name == "mw-v2-commit" {
                state.failCommit = false; return json([:], status: 503)
            }
            if state.wrongTitle && name == "mw-v2-commit" {
                state.wrongTitle = false
                var props = meta["appProperties"] as? [String: String] ?? [:]
                props["mwV2Title"] = "Different title"
                headers["appProperties"] = props
                return store(id: id, name: name, headers: headers, bytes: bytes, status: 409, in: &state)
            }
            if state.conflict && name == "mw-v2-commit" {
                state.conflict = false
                // The reserved slot was occupied between the caller's GET and POST.
                headers["sha256Checksum"] = String(repeating: "0", count: 64)
                return store(id: id, name: name, headers: headers, bytes: Data([0]), status: 409, in: &state)
            }
            return store(id: id, name: name, headers: headers, bytes: bytes, status: 201, in: &state)
        case ("GET", _) where url.path.hasPrefix("/drive/v3/files/"):
            guard let object = state.objects[url.lastPathComponent] else { return json([:], status: 404) }
            if arg("alt") == "media" {
                if state.damage && object.name == "mw-v2-part" {
                    return (200, Data(repeating: 0, count: object.bytes.count))
                }
                return (200, object.bytes)
            }
            return (200, object.headerJSON)
        default: return nil
        }
    }

    private static func store(id: String, name: String, headers: [String: Any], bytes: Data,
                              status: Int, in state: inout State) -> (Int, Data)? {
        guard let headerJSON = try? JSONSerialization.data(withJSONObject: headers) else { return nil }
        state.objects[id] = Object(name: name, headerJSON: headerJSON, bytes: bytes, created: state.objects.count)
        if status == 201, name == "mw-v2-part" { state.parts += 1 }
        return json(status == 201 ? ["id": id] : [:], status: status)
    }

    private static func multipart(_ request: URLRequest, boundary: String) -> ([String: Any], Data)? {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while body.count < DriveV2Lab.chunkSize + 4096 {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n < 0 { return nil }
                if n == 0 { break }
                body.append(contentsOf: buffer.prefix(n))
            }
        }
        let head = Data("\r\n\r\n".utf8)
        let separator = Data(("\r\n--" + boundary + "\r\n").utf8)
        let tail = Data(("\r\n--" + boundary + "--\r\n").utf8)
        guard let a = body.range(of: head), let b = body.range(of: separator),
              let z = body.range(of: tail, options: .backwards), a.upperBound <= b.lowerBound,
              let c = body.range(of: head, in: b.upperBound..<body.endIndex), c.upperBound <= z.lowerBound,
              let meta = (try? JSONSerialization.jsonObject(with: body.subdata(in: a.upperBound..<b.lowerBound))) as? [String: Any]
        else { return nil }
        return (meta, body.subdata(in: c.upperBound..<z.lowerBound))
    }
}

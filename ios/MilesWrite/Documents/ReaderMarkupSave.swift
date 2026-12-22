import CryptoKit
import Foundation

/// A page-local recovery copy; never part of sync/export or the committed drawing.
actor DocumentMarkupDrafts {
    static let shared = DocumentMarkupDrafts()
    private static let limit = 32 * 1024 * 1024
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "ReaderMarkupDrafts")) {
        self.directory = directory
    }

    struct Payload: Codable, Equatable, Sendable {
        let base: Data
        let ink: Data?
        var commitID: UUID? = nil
    }

    func read(_ key: String, base: Data) throws -> Payload? {
        let url = directory.appending(path: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Self.limit + 1
        guard size <= Self.limit else { throw DocumentError.large }
        let entry = try PropertyListDecoder().decode(Payload.self, from: Data(contentsOf: url))
        return entry.base == base ? entry : nil
    }

    func write(_ payload: Payload, key: String) throws {
        try Task.checkCancellation()
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(payload)
        guard bytes.count <= Self.limit else { throw DocumentError.large }
        try bytes.write(to: folder.appending(path: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ key: String, base: Data) throws {
        guard try read(key, base: base) != nil else { return }
        try FileManager.default.removeItem(at: directory.appending(path: key))
    }

    /// Retire only the exact draft consumed by a successful main checkpoint.
    func remove(_ key: String, matching payload: Payload) throws {
        guard try read(key, base: payload.base) == payload else { return }
        try FileManager.default.removeItem(at: directory.appending(path: key))
    }

    nonisolated static func digest(_ data: Data?) -> Data { Data(SHA256.hash(data: data ?? Data())) }

    nonisolated static func key(scope: String, document: String, page: Int, source: Data?) -> String {
        var bytes = Data("\(scope)|\(document)|\(page)|".utf8)
        bytes.append(digest(source))
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

extension BoardBlock {
    mutating func setReaderMarkup(_ ink: Data?, at page: Int) {
        var map = markupInk ?? [:]
        map[page] = ink
        markupInk = map.isEmpty ? nil : map
    }
}

enum ReaderMarkupCommitError: LocalizedError {
    case stale
    case write(CanvasController.SaveFailure)

    var errorDescription: String? {
        switch self {
        case .stale, .write(.conflict):
            String(localized: "笔记或讲义已经变化。批注未写入原件。", table: "Documents")
        case .write(.other):
            String(localized: "批注还没保存。请点保存重试。", table: "Documents")
        case let .write(failure):
            failure.guidance
        }
    }
}

@MainActor
enum ReaderMarkupSave {
    enum Failure: Error {
        case draft(any Error)
        case notebook(any Error)
    }

    static func perform(_ ink: Data?, key: String?, base: Data, drafts: DocumentMarkupDrafts = .shared,
                        onlyDraft: Bool = false, commit: () throws -> Void) async throws {
        let payload = DocumentMarkupDrafts.Payload(base: base, ink: ink, commitID: UUID())
        if let key {
            do { try await drafts.write(payload, key: key) }
            catch is CancellationError { throw CancellationError() }
            catch { throw Failure.draft(error) }
        }
        try Task.checkCancellation()
        guard !onlyDraft else { return }
        do { try commit() }
        catch { throw Failure.notebook(error) }
        // The commit already succeeded. A failed cleanup must not tell the
        // student to redo the confirmed write or remove a different draft.
        if let key { try? await drafts.remove(key, matching: payload) }
    }

    static func confirm(_ ink: Data?, target: BoardBlock, displayed: BoardBlock,
                        commit: ((BoardBlock, Data?) throws -> Void)?) throws -> BoardBlock {
        guard displayed.id == target.id, displayed.page == target.page, displayed.kind == target.kind,
              displayed.data == target.data, displayed.text == target.text,
              displayed.markupInk?[target.page] == target.markupInk?[target.page]
        else { throw ReaderMarkupCommitError.stale }
        try commit?(target, ink)
        var updated = displayed
        updated.setReaderMarkup(ink, at: target.page)
        return updated
    }
}

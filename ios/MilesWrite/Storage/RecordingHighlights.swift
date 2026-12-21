import Foundation
import CryptoKit

/// Numbering is transient and local to one request. Never trust timestamps invented by a model.
enum RecordingHighlights {
    struct Line: Sendable {
        let time: Double
        let text: String
    }
    struct Chapter: Sendable {
        let lines: [Line]
        var prompt: String {
            lines.enumerated().map { "[\($0.offset + 1)] \($0.element.text)" }.joined(separator: "\n")
        }

        func resolve(_ answer: String) throws -> [Recording.Cue] {
            var result = [Recording.Cue]()
            for line in answer.split(whereSeparator: { $0.isNewline }) {
                let item = String(line).tutorTrim.trimmingCharacters(in: CharacterSet(charactersIn: "-•* "))
                guard item.first == "[", let end = item.firstIndex(of: "]"),
                      let number = Int(item[item.index(after: item.startIndex)..<end]), number > 0,
                      number <= lines.count else { continue }
                let text = String(item[item.index(after: end)...]).tutorTrim
                guard !text.isEmpty, text.utf16.count <= 1200 else { continue }
                result.append(Recording.Cue(time: lines[number - 1].time, text: text))
                if result.count == 6 { break }
            }
            guard !result.isEmpty else {
                throw RecordingError(String(localized: "没有可定位的要点，请重试或使用本机摘录。", table: "Recording"))
            }
            return result
        }

        // Same task and priority; only the immutable transcript crosses the executor boundary.
        @concurrent func local() async throws -> [Recording.Cue] {
            try Task.checkCancellation()
            let chosen = RecordingHighlights.select(lines.map(\.text), limit: min(4, 1 + lines.count / 12))
            return try chosen.map { index in
                try Task.checkCancellation()
                return Recording.Cue(time: lines[index].time, text: RecordingHighlights.excerpt(lines[index].text, limit: 1))
            }
        }
    }

    /// Fixed groups keep edits in one portion from invalidating later checkpoints.
    static func chapters(_ rows: [Recording.Cue]) async throws -> [Chapter] {
        var result = [Chapter]()
        var pending = [Line]()
        var length = 0
        func flush() {
            if !pending.isEmpty { result.append(Chapter(lines: pending)) }
            pending.removeAll(keepingCapacity: true)
            length = 0
        }
        for (index, row) in rows.enumerated() {
            if index.isMultiple(of: 128) {
                try Task.checkCancellation()
                try await LocalWorkScheduler.shared.checkpoint(.summary)
                flush()
            }
            let text = row.display.components(separatedBy: .newlines).joined(separator: " ").tutorTrim
            guard !text.isEmpty else { continue }
            var units = text.utf16[...]
            while !units.isEmpty {
                var size = min(5200, units.count)
                if let end = units.prefix(size).last, (0xd800...0xdbff).contains(end) { size -= 1 }
                guard size > 0 else { throw RecordingError(String(localized: "录音数据超出限制")) }
                if length + size + 8 > 5800 { flush() }
                let segment = String(decoding: units.prefix(size), as: UTF16.self)
                pending.append(Line(time: row.time, text: segment))
                length += size + 8
                units = units.dropFirst(size)
            }
        }
        flush()
        guard !result.isEmpty else { throw RecordingError(String(localized: "未识别到语音，原录音已保留。")) }
        return result
    }

    /// Extractive only. The returned lines are copied from the supplied text.
    static func excerpt(_ text: String, limit: Int = 4) -> String {
        let input = String(text.prefix(64_000))
        var parts = [String]()
        input.enumerateSubstrings(in: input.startIndex..<input.endIndex, options: [.bySentences, .localized]) { str, _, _, stop in
            if let phrase = str?.tutorTrim, !phrase.isEmpty { parts.append(phrase) }
            if parts.count >= 800 { stop = true }
        }
        if parts.isEmpty { parts = input.split(whereSeparator: { $0.isNewline }).map { String($0).tutorTrim } }
        let selected = select(parts, limit: limit)
        return selected.map { String(parts[$0].prefix(480)) }.joined(separator: "\n")
    }

    private static func select(_ texts: [String], limit: Int) -> [Int] {
        let markers = ["因此", "结论", "重点", "注意", "作业", "考试", "定理", "关键", "所以", "結論", "重點",
                       "作業", "關鍵", "therefore", "important", "remember", "homework", "exam", "conclusion"]
        var seen = Set<String>()
        var scores = [(Int, Int)]()
        for (i, original) in texts.enumerated() {
            let key = original.lowercased().tutorTrim
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            let relevance = markers.reduce(0) { $0 + (key.contains($1) ? 75 : 0) }
            scores.append((i, relevance + min(60, key.count)))
        }
        return scores.sorted { a, b in a.1 == b.1 ? a.0 < b.0 : a.1 > b.1 }
            .prefix(max(0, limit)).map { $0.0 }.sorted()
    }

    @concurrent static func combined(_ rows: [Recording.Cue]) async throws -> [Recording.Cue] {
        try Task.checkCancellation()
        var seen = Set<String>()
        let distinct = rows.sorted { $0.time < $1.time }.filter { seen.insert($0.display.lowercased().tutorTrim).inserted }
        try Task.checkCancellation()
        guard !distinct.isEmpty, distinct.count <= 100_000 else {
            throw RecordingError(String(localized: "没有可定位的要点，请重试或使用本机摘录。", table: "Recording"))
        }
        return distinct
    }
}

/// Short-lived, non-synchronised cache. Only numbered replies are persisted, never the audio or transcript.
actor HighlightCache {
    static let shared = HighlightCache()
    private let folder: URL
    private let lifetime: TimeInterval = 3 * 24 * 60 * 60

    init(folder: URL = URL.cachesDirectory.appending(path: "VoiceHighlights-1", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let oldest = Date().addingTimeInterval(-lifetime)
        var fresh = [(URL, Date)]()
        for file in files where file.pathExtension == "txt" {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date > oldest {
                fresh.append((file, date))
            } else { try? fm.removeItem(at: file) }
        }
        for (file, _) in fresh.sorted(by: { $0.1 > $1.1 }).dropFirst(512) { try? fm.removeItem(at: file) }
    }

    /// Hashing and reading stay off the caller's actor. A refresh still needs
    /// the same write destination but must not read the old reply.
    func lookup(_ scope: [String], text: String, reuseReply: Bool) -> (key: URL, reply: String?) {
        let target = key(scope, text: text)
        return (target, reuseReply ? read(target) : nil)
    }

    private func key(_ scope: [String], text: String) -> URL {
        let serialized = (try? JSONEncoder().encode(scope + [text])) ?? Data(UUID().uuidString.utf8)
        let hash = SHA256.hash(data: serialized).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: hash + ".txt")
    }

    private func read(_ url: URL) -> String? {
        guard let meta = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let time = meta.contentModificationDate, time > Date().addingTimeInterval(-lifetime),
              let size = meta.fileSize, size <= 32_768 else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func save(_ text: String, at url: URL) {
        guard text.utf8.count <= 32_768 else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
    }
}

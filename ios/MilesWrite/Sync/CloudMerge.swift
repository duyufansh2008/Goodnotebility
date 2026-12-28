import PencilKit
import CryptoKit
import Foundation

/// A three-way merge between the last verified local hashes, the current
/// PencilKit export and the winning remote records since our cursor.
struct CloudMerge {
    typealias Object = CloudArchive.Object
    struct Decision: Equatable {
        let receipt: [String: CloudVersion]
        let local: [String: Data]
        let preferRemote: Bool
    }

    private var records: [String: Object] = [:]
    private var order: [String] = []
    private var title: String
    private let pull: CloudPull
    private let base: CloudCheckpoint
    private let local: CloudCheckpoint
    let conflicts: Set<String>

    init(pull: CloudPull, base: CloudCheckpoint, title: String, snapshot: Data) throws {
        guard !pull.deleted, !pull.cursor.isEmpty else { throw CloudFailure.conflict }
        self.pull = pull
        self.base = base
        self.title = title
        var staged = base
        _ = try CloudArchive.delta(title: title, board: snapshot, checkpoint: &staged)
        local = staged
        var divergent = Set<String>()
        for key in staged.pending.intersection(pull.received.keys) {
            let remote = try pull.received[key]?.value.map { item -> Data in
                let bytes = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes])
                return Data(SHA256.hash(data: bytes))
            }
            if staged.hashes[key] != remote { divergent.insert(key) }
        }
        // Page layout and coordinates travel in separate v1 records. When
        // either peer is laying out pages, edits made on top of the other
        // layout cannot safely be mixed, even if every item key is distinct.
        // The existing unmappable recovery path keeps both versions intact.
        let pageKey = "gn-pages"
        if let change = pull.received[pageKey] {
            let remoteLayout = try change.value.map { item in
                let encoded = try JSONSerialization.data(withJSONObject: item, options: [.sortedKeys, .withoutEscapingSlashes])
                return Data(SHA256.hash(data: encoded))
            }
            if remoteLayout != staged.hashes[pageKey],
               staged.pending.contains(where: { !$0.isEmpty && $0 != pageKey }) ||
               (staged.pending.contains(pageKey) && pull.received.keys.contains { !$0.isEmpty && $0 != pageKey }) {
                throw CloudFailure.unmappable
            }
        } else if staged.pending.contains(pageKey),
                  pull.received.keys.contains(where: { !$0.isEmpty && $0 != pageKey }) {
            throw CloudFailure.unmappable
        }
        conflicts = divergent
        try CloudArchive.enumerate(snapshot) { items in
            for var item in items {
                guard let raw = item["id"] as? String else { throw CloudFailure.invalid }
                let key = base.key(for: raw, tool: item["tool"] as? String)
                item["id"] = key
                records[key] = item
                order.append(key)
            }
        }
    }

    struct Impact: Identifiable {
        enum Area: String, CaseIterable {
            case title = "笔记名", layout = "页面排列", ink = "笔迹", text = "文字", attachment = "附件", other = "其他对象"
        }
        let id = UUID()
        var counts: [Area: Int] = [:]
        var removedHere = 0
        var removedThere = 0
        var total: Int { counts.values.reduce(0,+) }

        var description: String {
            var parts = Area.allCases.compactMap { area -> String? in
                guard let count = counts[area] else { return nil }
                return NSLocalizedString(area.rawValue, tableName: "Sync", comment: "") + " × \(count)"
            }
            if removedHere > 0 { parts.append(String(localized: "本机已删除", table: "Sync") + " × \(removedHere)") }
            if removedThere > 0 { parts.append(String(localized: "远端已删除", table: "Sync") + " × \(removedThere)") }
            return parts.joined(separator: " · ")
        }
    }

    // Use the same divergent keys as the merge decision. Never include the
    // actual text, document bytes or identifiers in the dialog.
    var impact: Impact {
        var result = Impact()
        for key in conflicts {
            let local = records[key], remote = pull.received[key]?.value
            let area: Impact.Area
            if key.isEmpty { area = .title }
            else {
                if local == nil { result.removedHere += 1 }
                if remote == nil { result.removedThere += 1 }
                switch (local ?? remote)?["tool"] as? String {
                case "notePages": area = .layout
                case "pencil", "marker", "eraser": area = .ink
                case "text": area = .text
                case "document": area = .attachment
                default: area = .other
                }
            }
            result.counts[area, default: 0] += 1
        }
        return result
    }

    func matchesSaved(_ snapshot: Data) throws -> Bool {
        var saved = local
        saved.pending.removeAll()
        return try CloudArchive.delta(title: title, board: snapshot, checkpoint: &saved).isEmpty
    }

    func decision(preferRemote: Bool) -> Decision {
        Decision(receipt: pull.received.mapValues(\.version), local: local.hashes, preferRemote: preferRemote)
    }

    /// Local-only keys remain pending. The persisted cursor, clock and hashes
    /// describe exactly the snapshot installed in the notebook.
    func merged(_ choice: Decision?) throws -> (CloudCopy, Set<String>, Set<String>) {
        if !conflicts.isEmpty {
            guard let choice, choice == decision(preferRemote: choice.preferRemote) else { throw CloudFailure.conflict }
        }
        var pending = local.pending
        var versions = base.versions ?? [:]
        var incoming = Set<String>()
        var next = records
        var keys = order
        var name = title
        var clock = base.clock
        for key in pull.received.keys.sorted() {
            guard let change = pull.received[key] else { continue }
            clock = max(clock, change.version.n)
            versions[key] = change.version
            if conflicts.contains(key) && choice?.preferRemote == false { continue }
            pending.remove(key)
            incoming.insert(key)
            if key.isEmpty {
                guard let raw = change.value?["title"] as? String, raw.utf16.count <= 100 else { throw CloudFailure.invalid }
                name = raw.isEmpty ? (base.board == "home" ? String(localized: "主页", table: "Sync") : String(localized: "云端画板")) : raw
            } else {
                if next[key] == nil { keys.append(key) }
                next[key] = change.value
            }
        }
        let data = try CloudArchive.portable(keys.compactMap { next[$0] })
        let copy = CloudCopy(id: base.board, title: name, data: data, revision: clock, versions: versions)
        return (copy, pending, incoming)
    }

    /// Preserve untouched native brush samples rather than re-inking them from
    /// web control points. Ambiguous eraser fragments need a separate copy.
    private func preservingInk(_ converted: PKDrawing, original: PKDrawing, before: [String],
                               after: [String], incoming: Set<String>) throws -> PKDrawing {
        let previous = original.strokes
        let updated = converted.strokes
        if before == after, incoming.isDisjoint(with: before) { return original }
        guard before.count == previous.count, after.count == updated.count else { throw CloudFailure.unmappable }
        let source = Dictionary(uniqueKeysWithValues: zip(before, previous))
        let sorted = after.sorted {
            let order = $0.compare($1, locale: Locale(identifier: "en_US"))
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        let result = zip(sorted, updated).map { key, stroke in
            !incoming.contains(key) ? (source[key] ?? stroke) : stroke
        }
        return PKDrawing(strokes: result)
    }

    @MainActor
    func apply(to original: Board, choice: Decision?) throws -> (Board, String, CloudCheckpoint) {
        let (copy, pending, incoming) = try merged(choice)
        var board = try WebBoard.read(copy.data, viewport: .zero)
        board.zoom = original.zoom
        board.center = original.center
        guard original.pages == nil || board.pages != nil else { throw CloudFailure.unmappable }
        if board.pages == nil { board.paper = original.paper }
        board.tools = original.tools
        board.inkGroups.merge(original.inkGroups) { _, previous in previous }
        func layer(_ record: Object) -> String? {
            guard let tool = record["tool"] as? String, tool == "pencil" || tool == "marker" else { return nil }
            guard let attachment = record["book"] as? Object,
                  let id = attachment["id"] as? String, let page = attachment["page"] as? Int else { return "" }
            return id + "/" + String(page - 1)
        }
        var before = [String: [String]](), after = [String: [String]]()
        for key in order {
            if let value = records[key], let page = layer(value) { before[page, default: []].append(key) }
        }
        try CloudArchive.enumerate(copy.data) { items in
            for value in items {
                if let page = layer(value), let id = value["id"] as? String { after[page, default: []].append(id) }
            }
        }
        let partitioned = try WebBoard.partitionPDFInk(original)
        board.drawing = try preservingInk(board.drawing, original: partitioned.drawing,
                                          before: before[""] ?? [], after: after[""] ?? [], incoming: incoming)
        let existing = Dictionary(uniqueKeysWithValues: partitioned.blocks.map { ($0.id, $0) })
        for i in board.blocks.indices {
            let id = board.blocks[i].id
            guard let previous = existing[id] else { continue }
            var merged = board.blocks[i]
            // A legacy peer moving the same preview may strip unknown fields.
            if merged.mathArchive == nil, previous.mathArchive != nil,
               merged.kind == .image, merged.diagram == nil, merged.milesPaper == nil, merged.data == previous.data {
                merged.mathArchive = previous.mathArchive
            }
            if merged.milesPaper == nil, previous.milesPaper != nil, merged.kind == .image,
               merged.diagram == nil, merged.mathArchive == nil, merged.data == previous.data {
                merged.milesPaper = previous.milesPaper
            }
            if !incoming.contains(id) {
                let pages = merged.pageInk
                merged = previous
                merged.pageInk = pages
            }
            if let pages = merged.pageInk {
                for (page, payload) in pages {
                    let key = id + "/" + String(page)
                    if let old = previous.pageInk?[page] {
                        let drawing = try preservingInk(PKDrawing(data: payload), original: PKDrawing(data: old),
                                                        before: before[key] ?? [], after: after[key] ?? [], incoming: incoming)
                        merged.pageInk?[page] = drawing.dataRepresentation()
                    }
                }
            }
            board.blocks[i] = merged
        }
        let normalized = try BoardStore.decode(BoardStore.encode(board))
        let encoded = try WebBoard.export(normalized, visible: .zero)
        var checkpoint = try CloudCheckpoint.linked(copy, native: encoded, cursor: pull.cursor)
        checkpoint.writer = base.writer
        checkpoint.pending = pending
        return (normalized, copy.title, checkpoint)
    }
}

import Foundation

/// An ephemeral hint about a successful local save, never a sync receipt or
/// another source of notebook data. Regions are in canonical board coordinates.
struct NotebookChangeSet: Sendable {
    struct Region: Equatable, Sendable {
        var bounds: CGRect
        var sheetIDs: Set<UUID>
        var objectIDs: Set<String>

        static func make(_ rects: [CGRect], pages: NotePages?, objects: Set<String> = []) -> Self? {
            guard !rects.isEmpty, rects.count <= 128 else { return nil }
            var box = CGRect.null
            var sheets = Set<UUID>()
            for rect in rects {
                guard !rect.isEmpty, !rect.isInfinite, rect.minX.isFinite, rect.maxX.isFinite,
                      rect.minY.isFinite, rect.maxY.isFinite else { return nil }
                box = box.union(rect)
                if let pages {
                    let range = pages.visible(rect)
                    guard range.count <= 64 else { return nil }
                    for i in range where pages.frame(i).intersects(rect) {
                        // The spare sheet has no durable identity yet.
                        guard pages.sheets.indices.contains(i) else { return nil }
                        sheets.insert(pages.sheets[i].id)
                    }
                }
            }
            return Self(bounds: box, sheetIDs: sheets, objectIDs: objects)
        }

        func union(_ other: Self) -> Self? {
            let sheets = sheetIDs.union(other.sheetIDs), objects = objectIDs.union(other.objectIDs)
            guard sheets.count <= 64, objects.count <= 64 else { return nil }
            return Self(bounds: bounds.union(other.bounds), sheetIDs: sheets, objectIDs: objects)
        }
    }

    // Different projections acknowledge different facts. Never use these to
    // skip a save, create a cloud receipt or decide two whole notebooks match.
    enum Projection {
        case pagedCover(CGRect), strokeAndObjectCounts, bodyRows, recordingPresence, driveRecords
    }

    static func preserves(_ view: Projection, across change: Scope) -> Bool {
        switch (view, change) {
        case (_, .viewport), (.bodyRows, .appendedInk), (.recordingPresence, .appendedInk):
            return true
        case let (.pagedCover(cover), .appendedInk(region)):
            return !cover.insetBy(dx: -2, dy: -2).intersects(region.bounds)
        default:
            return false
        }
    }

    /// Disposable evidence for independent consumers. NSCache is thread safe;
    /// a published immutable trail contains bounds/IDs, never strokes or bytes.
    /// Eviction, late completion, and multiple writers can cost a full read but
    /// cannot certify a gap. Readers must sample the actual files themselves.
    final class Ledger: @unchecked Sendable {
        static let shared = Ledger()
        private final class Trail {
            let events: [NotebookChangeSet]
            init(_ events: [NotebookChangeSet]) { self.events = events }
        }
        private let trails = NSCache<NSURL, Trail>()
        init() { trails.countLimit = 8 }
        func publish(_ changes: [NotebookChangeSet], at url: URL) {
            guard !changes.isEmpty, changes.count <= 32, changes.last?.url == url else {
                trails.removeObject(forKey: url as NSURL)
                return
            }
            trails.setObject(Trail(changes), forKey: url as NSURL)
        }
        func reset() { trails.removeAllObjects() }
        func unchanged(_ view: Projection, book: Notebook, from: BoardStore.JournalFiles,
                       through: BoardStore.JournalFiles) -> Bool {
            // A suffix can never change existing objects or move paper. For a
            // replacement checkpoint, do not infer that even from equal bounds.
            guard from.base != nil, from.base == through.base,
                  let events = trails.object(forKey: book.store.url as NSURL)?.events,
                  let proof = NotebookChangeSet.coverage(events, book: book, from: from, through: through)
            else { return false }
            return NotebookChangeSet.preserves(view, across: proof.scope)
        }
    }

    enum Scope: Equatable, Sendable {
        case all, viewport, readingPage, appendedInk(Region), textObjects(Region)

        func adding(_ other: Self) -> Self {
            switch (self, other) {
            case (.viewport, _): return other
            case (_, .viewport): return self
            case (.readingPage, .readingPage): return .readingPage
            case let (.textObjects(a), .textObjects(b)): return a.union(b).map(Self.textObjects) ?? .all
            case let (.appendedInk(a), .appendedInk(b)): return a.union(b).map(Self.appendedInk) ?? .all
            default: return .all
            }
        }
    }

    struct Commit: Sendable {
        let before: BoardStore.JournalFiles
        let after: BoardStore.JournalFiles?
        let checkpoint: UUID
        let scope: Scope
        let center: CGPoint
    }

    let notebookID: UUID
    let url: URL
    let session: UUID
    let sequence: Int
    let previousCheckpoint: UUID?
    let contentRevision: Int
    let commit: Commit

    /// Replay only a continuous chain to the actual file set being indexed.
    /// File names alone, timestamps alone or a newer in-memory revision are
    /// not sufficient. A skipped/evicted event deliberately costs a full pass.
    static func coverage(_ events: [Self], book: Notebook, from: BoardStore.JournalFiles,
                         through: BoardStore.JournalFiles) -> (scope: Scope, previousCheckpoint: UUID?, center: CGPoint)? {
        guard from != through, from.base != nil,
              let start = events.lastIndex(where: { $0.commit.before == from }),
              let last = events.last, last.commit.after == through else { return nil }
        let first = events[start]
        var files = from, seq = first.sequence
        var checkpoint = first.previousCheckpoint, content = first.contentRevision
        var scope = Scope.viewport
        for event in events[start...] {
            guard event.notebookID == book.id, event.url == book.store.url,
                  event.session == first.session, event.sequence == seq,
                  event.previousCheckpoint == checkpoint, event.contentRevision >= content,
                  event.commit.before == files, let after = event.commit.after, after.base != nil else { return nil }
            scope = scope.adding(event.commit.scope)
            files = after
            checkpoint = event.commit.checkpoint
            content = event.contentRevision
            seq &+= 1
        }
        return (scope, first.previousCheckpoint, last.commit.center)
    }
}

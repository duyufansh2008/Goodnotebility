import Foundation

// A session-local proof of recent Drive observations. A new observation
// invalidates any in-flight claim that the old board or settings were clean.
struct DriveChangeFeed {
    private(set) var generation: UInt64 = 0
    private var lastFeed: ContinuousClock.Instant?
    private(set) var cleanActiveID: String?
    private(set) var cleanPreferences = false
    var inspections = ShelfInspection()
    var cursor: String?

    #if DEBUG
    var pollingInstant: ContinuousClock.Instant?
    #endif
    private var now: ContinuousClock.Instant {
        #if DEBUG
        if let pollingInstant { return pollingInstant }
        #endif
        return .now
    }

    var isFresh: Bool {
        guard let lastFeed else { return false }
        return lastFeed.duration(to: now) < .seconds(35)
    }

    mutating func observe(_ changes: CloudArchive, after previousCursor: String?, current: UUID) {
        generation &+= 1
        let affected = changes.affectedIDs
        if previousCursor == nil || cleanActiveID.map(affected.contains) == true { cleanActiveID = nil }
        if previousCursor == nil || changes.preferencesChanged { cleanPreferences = false }
        lastFeed = now
        inspections.advance(changed: affected, current: current)
    }

    // A failed fetch loses freshness but must retry from the same cursor.
    mutating func invalidate() {
        lastFeed = nil
        inspections = ShelfInspection()
    }

    mutating func stopShelf() {
        cursor = nil
        invalidate()
    }

    mutating func invalidateActive() { cleanActiveID = nil }
    mutating func invalidatePreferences() { cleanPreferences = false }

    mutating func confirmActive(_ board: String, observed stamp: UInt64) {
        if stamp == generation { cleanActiveID = board }
    }

    mutating func confirmPreferences(observed stamp: UInt64) {
        cleanPreferences = stamp == generation
    }
}

// One wait set per account. The account owns the actual blockers, including
// the editor; no cached copy of modal or workspace state can become stale.
@MainActor
final class DriveReloadSignals {
    private var waiters = [UUID: AsyncStream<Void>.Continuation]()

    func wakeIfAllowed(blocked: Bool) {
        guard !waiters.isEmpty, !blocked else { return }
        for wake in waiters.values { wake.finish() }
    }

    func wait(whileBlocked blocked: () -> Bool) async throws {
        try Task.checkCancellation()
        // No suspension between the predicate and registration. A release before
        // the iterator starts is recorded by finish(), and cancellation wakes it.
        guard blocked() else { return }
        let id = UUID()
        let (stream, wake) = AsyncStream<Void>.makeStream()
        waiters[id] = wake
        defer { waiters[id] = nil }
        for await _ in stream {}
        try Task.checkCancellation()
    }
}

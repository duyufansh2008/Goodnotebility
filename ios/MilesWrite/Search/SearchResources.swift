import Foundation

/// Tickets arbitrate only the lifetime of an already-loaded working set.
/// Requests and their scheduling remain the responsibility of the existing callers.
struct SearchRuntimeUse {
    private(set) var users = 0
    private(set) var generation: UInt64 = 0
    mutating func invalidate() { generation &+= 1 }
    mutating func enter() { invalidate(); users += 1 }
    mutating func leave() { precondition(users > 0); users -= 1 }
    func canRetire(_ ticket: UInt64) -> Bool { users == 0 && generation == ticket }
}

/// These bytes are held only to memoize an exact SHA-256, never as source or index data.
/// Isolated by BoardSearchIndex; there is no await between lookup, hashing and admission.
struct SearchAttachmentDigests {
    private var entries = [(bytes: Data, digest: String)]()
    private var reducedUntil: ContinuousClock.Instant?
    private static let normalBudget = 32 * 1024 * 1024
    private static let pressureBudget = 1024 * 1024
    var retainedBytes: Int { entries.reduce(0) { $0 + $1.bytes.count } }

    mutating func removeAll() { entries.removeAll() } // Do not reset the pressure deadline.

    mutating func memoryWarning(until deadline: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) {
        guard deadline > now else { return }
        reducedUntil = max(reducedUntil ?? deadline, deadline)
        // Keep recent small hits instead of repeatedly flushing them on duplicate warnings.
        entries.removeAll { $0.bytes.count > Self.pressureBudget }
        while retainedBytes > Self.pressureBudget { entries.removeFirst() }
    }

    mutating func cached(_ bytes: Data) -> String? {
        guard let i = entries.lastIndex(where: { $0.bytes == bytes }) else { return nil }
        let hit = entries.remove(at: i)
        entries.append(hit)
        return hit.digest
    }

    mutating func digest(_ bytes: Data, now: ContinuousClock.Instant? = nil) -> String {
        if let hit = cached(bytes) { return hit }
        let digest = SearchStore.hash(bytes)
        if let deadline = reducedUntil, (now ?? .now) >= deadline { reducedUntil = nil }
        let budget = reducedUntil == nil ? Self.normalBudget : Self.pressureBudget
        guard bytes.count <= budget else { return digest }
        while entries.count >= 8 || retainedBytes > budget - bytes.count { entries.removeFirst() }
        entries.append((bytes, digest))
        return digest
    }
}

/// Owned by BoardSearchIndex. Each waiting task gets its own cancellable stream;
/// cancelling one background job must never unblock its siblings.
struct SearchManualInkActivity {
    private var active = 0
    private var waiters = [UUID: AsyncStream<Void>.Continuation]()

    mutating func begin() { active += 1 }
    mutating func end() {
        precondition(active > 0)
        active -= 1
        guard active == 0 else { return }
        for signal in waiters.values { signal.finish() }
        waiters.removeAll()
    }

    mutating func registerIfBusy() -> (id: UUID, signal: AsyncStream<Void>)? {
        guard active > 0 else { return nil }
        let id = UUID()
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        waiters[id] = continuation
        return (id, signal)
    }

    mutating func remove(_ id: UUID) { waiters.removeValue(forKey: id)?.finish() }
}

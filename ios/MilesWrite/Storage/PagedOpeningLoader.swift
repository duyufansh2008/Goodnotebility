import Foundation

#if DEBUG && targetEnvironment(simulator)
// XCTest creates its own temporary library; only exact synthetic files inside
// that root can take part. The environment is never used as an arbitrary path.
struct OpeningUITestFixture {
    let a: UUID
    let b: UUID
    let root: URL
    let holdA: Bool

    private static let keys = ["MW_UI_OPENING_A", "MW_UI_OPENING_B", "MW_UI_OPENING_MODE"]
    static var isRequested: Bool {
        let env = ProcessInfo.processInfo.environment
        return keys.contains { env[$0] != nil }
    }

    static let active: Self? = {
        let env = ProcessInfo.processInfo.environment
        guard let rawA = env["MW_UI_OPENING_A"], let rawB = env["MW_UI_OPENING_B"],
              let a = UUID(uuidString: rawA), let b = UUID(uuidString: rawB),
              a.uuidString == rawA, b.uuidString == rawB, a != b,
              let mode = env["MW_UI_OPENING_MODE"], mode == "hold" || mode == "reopen" else { return nil }
        let root = FileManager.default.temporaryDirectory.appending(path: "MW-UI-Opening-" + rawA + "-" + rawB,
                                                                   directoryHint: .isDirectory)
        return .init(a: a, b: b, root: root, holdA: mode == "hold")
    }()

    func url(_ id: UUID) -> URL { root.appending(path: id.uuidString + ".mwpk") }
    func matches(_ store: BoardStore, book: UUID) -> Bool {
        store.bookID == book && store.url.standardizedFileURL == url(book).standardizedFileURL
    }
}
#endif

extension PagedOpening {
    // Actor work executes off the editor's actor. Fast A→B navigation cannot
    // queue several simultaneous full PencilKit decodes under memory pressure.
    actor Loader {
        static let shared = Loader()
        #if DEBUG && targetEnvironment(simulator)
        private enum FixtureState: Equatable { case unused, held, returned, expired }
        private var fixtureState: FixtureState = .unused
        private var hold: CheckedContinuation<Bool, Never>?
        private var receipt: CheckedContinuation<Bool, Never>?
        private var awaitingHold: AsyncStream<Bool>.Continuation?
        private var deadline: Task<Void, Never>?

        // Only the seeded test notebook has a controlled late result. This suspension
        // follows the real decode and leaves the loader actor available to every other read.
        func complete(_ store: BoardStore) async throws -> (Board, BoardStore.JournalFiles) {
            let result = try PagedOpening.complete(store)
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  fixture.matches(store, book: fixture.a), fixtureState == .unused else { return result }
            fixtureState = .held
            let released = await withCheckedContinuation { continuation in
                hold = continuation
                awaitingHold?.yield(true)
                awaitingHold?.finish()
                awaitingHold = nil
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    await self?.expireFixtureHold()
                }
            }
            deadline?.cancel()
            deadline = nil
            fixtureState = released ? .returned : .expired
            receipt?.resume(returning: released)
            receipt = nil
            // Return the captured result even when A's UI task was cancelled. The
            // normal caller must still reject it using its cancellation/owner checks.
            return result
        }

        func testFixtureHasHeldResult(_ store: BoardStore) async -> Bool {
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  fixture.matches(store, book: fixture.a) else { return false }
            if fixtureState == .held { return hold != nil }
            guard fixtureState == .unused, awaitingHold == nil else { return false }
            let (stream, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
            awaitingHold = continuation
            for await entered in stream { return entered }
            awaitingHold = nil
            return false
        }

        private func expireFixtureHold() {
            guard let waiting = hold else { return }
            hold = nil
            waiting.resume(returning: false)
        }

        func releaseFixtureAfterSaving(_ store: BoardStore) async -> Bool {
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  fixture.matches(store, book: fixture.b),
                  fixtureState == .held, let waiting = hold, receipt == nil else { return false }
            hold = nil
            return await withCheckedContinuation { continuation in
                receipt = continuation
                waiting.resume(returning: true)
            }
        }
        #else
        func complete(_ store: BoardStore) throws -> (Board, BoardStore.JournalFiles) {
            try PagedOpening.complete(store)
        }
        #endif
        func project(_ store: BoardStore, ticket: Ticket, files: BoardStore.JournalFiles) throws -> ProjectedPages {
            try Task.checkCancellation()
            return try PagedOpening.read(store: store, ticket: ticket, files: files)
        }
    }
}

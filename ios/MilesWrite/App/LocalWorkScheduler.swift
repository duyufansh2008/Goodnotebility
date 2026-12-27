import BackgroundTasks
import PencilKit
import SwiftUI
import Combine
import os

/// Instruments intervals contain category names only. No notebook identifiers,
/// paths, input coordinates or recognized content are attached.
enum BoardSignposts {
    static let work = OSSignposter(subsystem: "bar.miles.MilesWrite", category: "Canvas")
    static func begin(_ name: StaticString) -> OSSignpostIntervalState? {
        guard work.isEnabled else { return nil }
        return work.beginInterval(name, id: work.makeSignpostID())
    }
    static func end(_ name: StaticString, _ state: OSSignpostIntervalState?) {
        if let state { work.endInterval(name, state) }
    }
}

/// Cooperative admission at batch boundaries only. Neither the input path nor
/// the microphone queue ever waits for a worker, an actor or a semaphore here.
@MainActor
final class LocalWorkScheduler: ObservableObject {
    static let shared = LocalWorkScheduler()
    /// Request a base priority for best-effort indexing, not a ceiling on runtime
    /// priority donation. Do not raise work that is already running at background.
    nonisolated static func automaticIndexPriority(inheriting caller: TaskPriority = Task.currentPriority) -> TaskPriority {
        min(caller, .utility)
    }

    enum Job: Sendable, Hashable {
        case indexing, recognition, recordedSpeech, summary, thumbnail, shelf, practice
        // Tasks with no visible result yet: PDF neighbour warming and automatic OCR preparation.
        // Unlike demanded results they can wait through low power or a recording.
        case prefetch
    }
    struct Load {
        var writing = false
        var speech = false
        var capturing = false
        var lowPower = false
        var warm = false
        var hot = false
        var recovering = false

        var suspendOCR: Bool { speech || hot || lowPower || recovering }
        func shouldWait(_ job: Job) -> Bool {
            switch job {
            case .shelf: return writing || hot || recovering || capturing || speech
            case .thumbnail: return writing || recovering || hot
            case .prefetch: return writing || capturing || speech || warm || hot || lowPower || recovering
            case .practice: return writing || capturing || speech || recovering || hot
            case .indexing: return writing || capturing || warm || suspendOCR
            case .recognition: return writing || suspendOCR
            case .recordedSpeech: return writing || recovering || hot
            case .summary: return writing || recovering || speech || capturing || hot
            }
        }
    }

    private var writers = NSHashTable<PencilTrace>.weakObjects()
    private let nativeWriters = NSHashTable<PKCanvasView>.weakObjects()
    private var voices = NSHashTable<RecordingSession>.weakObjects()
    private var settleUntil = ContinuousClock.now
    // Only spread the first wave after contention. Steady state scans do not
    // sleep per word or per page. The live recording and save queues never enter.
    private var nextResume = ContinuousClock.now
    private var resumeWindow = ContinuousClock.now
    private var resumed = Set<Job>()
    private func beginRecoveryWave(at time: ContinuousClock.Instant) {
        nextResume = time
        resumeWindow = time + .milliseconds(900)
        resumed.removeAll(keepingCapacity: true)
    }

    static func delay(for job: Job) -> Duration {
        switch job {
        case .thumbnail: .zero
        case .recordedSpeech, .recognition: .milliseconds(30)
        case .indexing: .milliseconds(85)
        case .shelf: .milliseconds(135)
        case .summary, .practice: .milliseconds(190)
        case .prefetch: .milliseconds(240)
        }
    }
    private var waiters = [UUID: AsyncStream<Void>.Continuation]()
    private var notifications = Set<AnyCancellable>()
    private var fallback: Task<Void, Never>?
    private var signalGeneration: UInt = 0
    private var neighbourInFlight = false
    #if DEBUG
    // Only a private test instance can use fixed device conditions. Keep
    // contention, cancellation, wake-up and permit ownership on the real path.
    private var neighbourWaitProbe: (() -> Void)?
    convenience init(neighbourWaitProbe: @escaping () -> Void) {
        self.init()
        self.neighbourWaitProbe = neighbourWaitProbe
    }
    #endif
    @Published private(set) var systemRestricted: Bool

    // Read thermalState *before* registration as required by Foundation. Take another
    // sample after subscribing to close the observation-start window.
    private struct SystemConditions {
        let thermal: ProcessInfo.ThermalState
        let lowPower: Bool
        init(_ system: ProcessInfo = .processInfo) {
            thermal = system.thermalState
            lowPower = system.isLowPowerModeEnabled
        }
        var hot: Bool { thermal == .serious || thermal == .critical }
    }
    private var conditions: SystemConditions

    init() {
        let initial = SystemConditions()
        conditions = initial
        systemRestricted = initial.hot || initial.lowPower
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in self?.refreshSystemConditions() }
            }.store(in: &notifications)
        }
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.memoryWarning() } }
            .store(in: &notifications)
        refreshSystemConditions()
    }

    private func refreshSystemConditions() {
        conditions = SystemConditions()
        let restricted = conditions.hot || conditions.lowPower
        if systemRestricted != restricted { systemRestricted = restricted }
        loadChanged()
    }

    func loadChanged() {
        if !waiters.isEmpty { beginRecoveryWave(at: max(.now, settleUntil)) }
        signalWaiters()
    }

    private func signalWaiters() {
        signalGeneration &+= 1
        fallback?.cancel()
        fallback = nil
        let pending = waiters.values
        waiters.removeAll(keepingCapacity: true)
        for waiter in pending { waiter.finish() }
    }

    private func waitForChange(since generation: UInt, weakOwner: Bool = false) async throws {
        try Task.checkCancellation()
        guard generation == signalGeneration else { return }
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        waiters[id] = continuation
        defer {
            waiters[id] = nil
            if waiters.isEmpty { fallback?.cancel(); fallback = nil }
        }
        // Weak input owners may disappear without a final event. All waiting jobs
        // share one recovery wake, rather than one timer per thumbnail/page/worker.
        if weakOwner && fallback == nil {
            fallback = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5), tolerance: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.signalWaiters()
            }
        }
        for await _ in stream {}
        try Task.checkCancellation()
    }

    /// Keep at most one speculative tile queued for the raster actor. A visible
    /// page does not wait for this permit. Synchronous drawing already in progress
    /// is not interruptible: check demand again at the next tile boundary.
    func beginNeighbourPDF() async throws {
        while true {
            try await checkpoint(.prefetch)
            try Task.checkCancellation()
            if load.shouldWait(.prefetch) { continue }
            if !neighbourInFlight { neighbourInFlight = true; return }
            #if DEBUG
            neighbourWaitProbe?()
            #endif
            try await waitForChange(since: signalGeneration)
        }
    }

    func endNeighbourPDF() {
        neighbourInFlight = false
        signalWaiters()
    }
    // A serial actor does not bound memory across awaits. Several automatic
    // callers can otherwise retain different decoded Boards while waiting for
    // Vision, PencilKit or the search store. Reserve one *logical* working set
    // before loading, not a guessed CPU/GPU percentage or a byte limit on a book.
    private var notebookOwner: UUID?
    private var notebookQueue = [(id: UUID, signal: AsyncStream<Void>.Continuation)]()

    /// Only for automatic extraction. The operation must not re-enter this
    /// permit. User search/rebuild, saves, sync, PencilKit and PDF use no slot.
    func withAutomaticNotebook(_ operation: @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        let id = UUID()
        if notebookOwner == nil {
            notebookOwner = id
        } else {
            let (stream, signal) = AsyncStream<Void>.makeStream()
            notebookQueue.append((id, signal))
            // Task cancellation also ends iteration. No polling, semaphore or
            // lock around a suspended operation; a release wakes one waiter.
            for await _ in stream {}
        }
        defer { releaseNotebook(id) }
        try Task.checkCancellation()
        try await operation()
    }

    private func releaseNotebook(_ id: UUID) {
        guard notebookOwner == id else {
            // Cancellation before handoff: do not release the real owner.
            notebookQueue.removeAll { $0.id == id }
            return
        }
        guard !notebookQueue.isEmpty else { notebookOwner = nil; return }
        let next = notebookQueue.removeFirst()
        notebookOwner = next.id
        next.signal.finish()
    }

    private var recovery: Task<Void, Never>?
    @Published private(set) var recovering = false
    @Published private(set) var speechCount = 0
    var busy: Bool { recovering || speechCount > 0 }

    func register(_ session: RecordingSession) { voices.add(session) }
    func contact(_ source: PencilTrace, active: Bool) {
        if active { writers.add(source) }
        else {
            writers.remove(source)
            settleUntil = .now + .milliseconds(320)
            beginRecoveryWave(at: settleUntil)
            loadChanged()
        }
    }

    // Journal pen/marker and the PDF annotation editor have no active passive
    // trace. Observe PencilKit's real begin/end edges; never process input samples.
    func nativeContact(_ canvas: PKCanvasView, active: Bool) {
        if active {
            nativeWriters.add(canvas)
            // PencilKit can call its delegate before the recognizer changes state.
            settleUntil = max(settleUntil, .now + .milliseconds(320))
        } else if nativeWriters.contains(canvas) {
            nativeWriters.remove(canvas)
            settleUntil = .now + .milliseconds(320)
            beginRecoveryWave(at: settleUntil)
            loadChanged()
        }
    }

    func beginSpeech(live: Bool) async throws {
        // Independent windows can recover different recordings. Admit one
        // offline decoder at a time and always let live audio enter immediately.
        while !live && speechCount > 0 { try await waitForChange(since: signalGeneration) }
        try Task.checkCancellation()
        speechCount += 1
    }
    func endSpeech() { speechCount = max(0, speechCount - 1); loadChanged() }

    func memoryWarning() {
        recovery?.cancel()
        if !recovering { recovering = true }
        loadChanged()
        Task { await DocumentRasterizer.shared.releasePDF() }
        let deadline = ContinuousClock.now + .seconds(20)
        Task { await BoardSearchIndex.shared.memoryWarning(until: deadline) }
        recovery = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.recovering = false
            self?.loadChanged()
        }
    }

    private var load: Load {
        #if DEBUG
        if neighbourWaitProbe != nil { return Load() }
        #endif
        let nativeWriting = nativeWriters.allObjects.contains { canvas in
            let state = canvas.drawingGestureRecognizer.state
            return canvas.window != nil && (state == .began || state == .changed)
        }
        return Load(writing: nativeWriting || writers.allObjects.contains { $0.trackingInput } || ContinuousClock.now < settleUntil,
                    speech: speechCount > 0, capturing: voices.allObjects.contains { $0.capturing },
                    lowPower: conditions.lowPower || UserDefaults.standard.bool(forKey: "lowPower"),
                    warm: conditions.thermal == .fair, hot: conditions.hot,
                    recovering: recovering)
    }

    // A model slot may have waited behind a long local answer after passing its
    // earlier checkpoint. Re-check without sleeping while holding that slot.
    fileprivate var canStartRecognitionNow: Bool { !load.shouldWait(.recognition) }

    func checkpoint(_ job: Job) async throws {
        let interval = BoardSignposts.begin("Worker admission")
        defer { BoardSignposts.end("Worker admission", interval) }
        while true {
            try Task.checkCancellation()
            let current = load
            // The search owner restarts the OCR pass when the restriction lifts.
            // Drop in-flight model references rather than pinning them during ASR.
            if (job == .recognition || job == .indexing) && current.suspendOCR {
                throw CancellationError()
            }
            if !current.shouldWait(job) && !(job == .recordedSpeech && speechCount > 1) {
                if current.hot || current.lowPower || current.capturing || current.warm {
                    try await Task.sleep(for: .milliseconds(current.hot ? 200 : current.warm ? 100 : 50))
                    try Task.checkCancellation()
                    if load.shouldWait(job) { continue }
                }
                try Task.checkCancellation()
                let now = ContinuousClock.now
                if now < resumeWindow, job != .thumbnail, !resumed.contains(job) {
                    let start = max(nextResume, resumeWindow - .milliseconds(900) + Self.delay(for: job))
                    if now < start {
                        try await Task.sleep(until: start, clock: .continuous)
                        continue // recheck writing, speech and temperature after each wake
                    }
                    resumed.insert(job)
                    nextResume = now + .milliseconds(65)
                }
                return
            }
            if current.writing && ContinuousClock.now < settleUntil {
                try await Task.sleep(until: settleUntil, clock: .continuous)
            } else {
                try await waitForChange(since: signalGeneration, weakOwner: current.writing || current.capturing)
            }
        }
    }
}

/// Only work explicitly enabled in the last unlocked workspace is eligible.
/// The scheduler may relaunch us without a view. Never create a library, fetch
/// credentials, download models or collect review questions in this path.
@MainActor
enum OfflineMaintenance {
    static let identifier = "bar.miles.MilesWrite.index"
    private static let key = "studyScheduledWorkspace"
    private static var active: Task<Void, Never>?
    private static var enabled: Bool {
        UserDefaults.standard.bool(forKey: "studyBackgroundIndex") && (InkOptions.enabled || InkOptions.images)
    }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            let job = Task(priority: LocalWorkScheduler.automaticIndexPriority()) { @MainActor in
                let ok = await process()
                task.setTaskCompleted(success: ok && !Task.isCancelled)
                active = nil
            }
            active = job
            task.expirationHandler = { job.cancel() }
        }
    }

    static func cancel() {
        active?.cancel()
        UserDefaults.standard.removeObject(forKey: key)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    static func schedule(_ workspace: String) {
        guard enabled else { cancel(); return }
        UserDefaults.standard.set(workspace, forKey: key)
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 300)
        // A refused request is harmless. The regular idle pass remains active.
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func process() async -> Bool {
        guard enabled, let workspace = UserDefaults.standard.string(forKey: key),
              workspace.isEmpty || (workspace.count == 64 && workspace.allSatisfy({ $0.isHexDigit })) else { return false }
        func eligible() -> Bool {
            !Task.isCancelled && enabled && UserDefaults.standard.string(forKey: key) == workspace &&
            UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState != .active &&
            ProcessInfo.processInfo.thermalState == .nominal && !LocalWorkScheduler.shared.busy
        }
        guard eligible() else {
            if !Task.isCancelled && enabled && !UIApplication.shared.isProtectedDataAvailable { schedule(workspace) }
            return false
        }
        let root = URL.applicationSupportDirectory
        let directory = workspace.isEmpty ? root : root.appending(path: "Workspaces").appending(path: workspace)
        do {
            try SearchModel.checkPower()
            let books = try await Task.detached(priority: LocalWorkScheduler.automaticIndexPriority()) {
                try Library.index(at: directory)
            }.value
            let worker = BoardSearchIndex.shared
            for book in books where !book.archived {
                guard eligible() else { return false }
                try SearchModel.checkPower()
                try await LocalWorkScheduler.shared.withAutomaticNotebook {
                    try await LocalWorkScheduler.shared.checkpoint(.indexing)
                    // An expiration, unlock or foreground transition can happen in the queue.
                    guard eligible() else { throw CancellationError() }
                    try await worker.update(book, ink: false, background: true)
                    // A cold launch must not cache a degraded pass as a full
                    // Paddle result. Let the normal foreground pass load the model.
                    if eligible(), InkOptions.enabled, InkOptions.mode == "pencil" || InkOptions.mode == "vision" {
                        try await worker.update(book, ink: true, background: true)
                    }
                }
            }
            return true
        } catch { return false }
    }
}

// A process-wide execution slot, not a model or a result cache. Only leaf model
// work enters: no storage loads, downloads, public tools, notebook permits or
// scheduler checkpoints while holding it. Interactive work can overtake short
// background chunks, but never indefinitely when both queues are occupied.
actor LocalInferenceGate {
    enum Priority: Sendable { case interactive, background }
    static let shared = LocalInferenceGate()
    private var owner: UUID?
    private var queue: [(UUID, Priority, AsyncStream<Void>.Continuation)] = []
    private var overtakes = 0

    private func enter(_ id: UUID, priority: Priority) async throws -> Bool {
        try Task.checkCancellation()
        if owner == nil { owner = id; return false }
        let (stream, wake) = AsyncStream<Void>.makeStream()
        queue.append((id, priority, wake))
        for await _ in stream {}
        // Cancellation and handoff can race. Release only our own slot; an
        // abandoned queued request never resumes or releases a different owner.
        if Task.isCancelled {
            leave(id)
            throw CancellationError()
        }
        assert(owner == id)
        return true
    }

    private func leave(_ id: UUID) {
        guard owner == id else { queue.removeAll { $0.0 == id }; return }
        guard !queue.isEmpty else { owner = nil; overtakes = 0; return }
        let background = queue.firstIndex { $0.1 == .background }
        let interactive = queue.firstIndex { $0.1 == .interactive }
        let index: Int
        if let background, let interactive, interactive > background, overtakes < 3 {
            index = interactive
            overtakes += 1
        } else {
            index = 0
            if queue[0].1 == .background || background == nil { overtakes = 0 }
        }
        let next = queue.remove(at: index)
        owner = next.0
        next.2.finish()
    }

    // Keep synchronous native/Accelerate operations on the caller's actor.
    // The ordinary async variant below is only for genuinely asynchronous work.
    static func recognition<T>(_ priority: Priority,
                               isolation: isolated (any Actor)? = #isolation,
                               _ work: () throws -> T) async throws -> T {
        while true {
            let id = UUID()
            let waited = try await shared.enter(id, priority: priority)
            if waited {
                let ready = await LocalWorkScheduler.shared.canStartRecognitionNow
                if !ready {
                    await shared.leave(id)
                    try await LocalWorkScheduler.shared.checkpoint(.recognition)
                    continue
                }
            }
            do {
                try Task.checkCancellation()
                let result = try work()
                try Task.checkCancellation()
                await shared.leave(id)
                return result
            } catch {
                await shared.leave(id)
                throw error
            }
        }
    }

    // Borrow the caller's actor: e.g. a Paddle session stays on its search
    // actor, and neither PencilKit input nor a thread waits on a semaphore.
    static func run<T>(_ priority: Priority, gate: LocalInferenceGate = .shared,
                       isolation: isolated (any Actor)? = #isolation,
                       _ work: () async throws -> T) async throws -> T {
        let id = UUID()
        _ = try await gate.enter(id, priority: priority)
        do {
            try Task.checkCancellation()
            let result = try await work()
            try Task.checkCancellation()
            await gate.leave(id)
            return result
        } catch {
            await gate.leave(id)
            throw error
        }
    }
}

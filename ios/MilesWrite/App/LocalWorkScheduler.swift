import BackgroundTasks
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
    enum Job: Sendable, Hashable { case indexing, recognition, recordedSpeech, summary, thumbnail, shelf, practice }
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
            case .practice: return writing || capturing || speech || recovering || hot
            case .indexing: return writing || capturing || warm || suspendOCR
            case .recognition: return writing || suspendOCR
            case .recordedSpeech: return writing || recovering || hot
            case .summary: return writing || recovering || speech || capturing || hot
            }
        }
    }

    private var writers = NSHashTable<PencilTrace>.weakObjects()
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
        }
    }
    private var waiters = [UUID: AsyncStream<Void>.Continuation]()
    private var notifications = Set<AnyCancellable>()

    init() {
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in self?.loadChanged() }
            }.store(in: &notifications)
        }
    }

    func loadChanged() {
        if !waiters.isEmpty { beginRecoveryWave(at: max(.now, settleUntil)) }
        let pending = waiters.values
        waiters.removeAll(keepingCapacity: true)
        for waiter in pending { waiter.finish() }
    }

    private func waitForChange() async throws {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        waiters[id] = continuation
        defer { waiters[id] = nil }
        // Weak input owners may disappear without a final event. A single
        // low-frequency fallback prevents an orphaned wait in that case.
        let fallback = Task {
            do { try await Task.sleep(for: .seconds(5), tolerance: .seconds(1)) }
            catch { return }
            continuation.finish()
        }
        defer { fallback.cancel() }
        for await _ in stream {}
        try Task.checkCancellation()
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

    func beginSpeech(live: Bool) async throws {
        // Independent windows can recover different recordings. Admit one
        // offline decoder at a time and always let live audio enter immediately.
        while !live && speechCount > 0 { try await waitForChange() }
        try Task.checkCancellation()
        speechCount += 1
    }
    func endSpeech() { speechCount = max(0, speechCount - 1); loadChanged() }

    func memoryWarning() {
        recovery?.cancel()
        recovering = true
        Task { await DocumentRasterizer.shared.releasePDF() }
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.recovering = false
            self?.loadChanged()
        }
    }

    private var load: Load {
        let system = ProcessInfo.processInfo
        return Load(writing: writers.allObjects.contains { $0.trackingInput } || ContinuousClock.now < settleUntil,
                    speech: speechCount > 0, capturing: voices.allObjects.contains { $0.capturing },
                    lowPower: system.isLowPowerModeEnabled || UserDefaults.standard.bool(forKey: "lowPower"),
                    warm: system.thermalState == .fair,
                    hot: system.thermalState == .serious || system.thermalState == .critical,
                    recovering: recovering)
    }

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
                try await waitForChange()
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
            let job = Task { @MainActor in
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
            let books = try await Task.detached(priority: .utility) { try Library.index(at: directory) }.value
            let worker = BoardSearchIndex.shared
            for book in books where !book.archived {
                guard eligible() else { return false }
                try SearchModel.checkPower()
                try await LocalWorkScheduler.shared.checkpoint(.indexing)
                try await worker.update(book, ink: false, background: true)
                // A cold launch must not cache a degraded pass as a full
                // Paddle result. Let the normal foreground pass load the model.
                if eligible(), InkOptions.enabled, InkOptions.mode == "pencil" || InkOptions.mode == "vision" {
                    try await worker.update(book, ink: true, background: true)
                }
            }
            return true
        } catch { return false }
    }
}

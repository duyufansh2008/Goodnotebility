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
    enum Job: Sendable { case indexing, recognition, recordedSpeech, summary, thumbnail, shelf, practice }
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

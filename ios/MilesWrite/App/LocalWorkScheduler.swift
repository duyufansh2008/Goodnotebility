import SwiftUI

/// Cooperative admission at batch boundaries only. Neither the input path nor
/// the microphone queue ever waits for a worker, an actor or a semaphore here.
@MainActor
final class LocalWorkScheduler: ObservableObject {
    static let shared = LocalWorkScheduler()
    enum Job: Sendable { case indexing, recognition, recordedSpeech, summary, thumbnail }
    struct Load {
        var writing = false
        var speech = false
        var capturing = false
        var lowPower = false
        var hot = false
        var recovering = false

        var suspendOCR: Bool { speech || hot || lowPower || recovering }
        func shouldWait(_ job: Job) -> Bool {
            switch job {
            case .thumbnail: return writing || recovering
            case .indexing: return writing || capturing || suspendOCR
            case .recognition: return writing || suspendOCR
            case .recordedSpeech: return writing || recovering
            case .summary: return writing || recovering || speech || capturing
            }
        }
    }

    private var writers = NSHashTable<PencilTrace>.weakObjects()
    private var voices = NSHashTable<RecordingSession>.weakObjects()
    private var settleUntil = ContinuousClock.now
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
        }
    }

    func beginSpeech(live: Bool) async throws {
        // Independent windows can recover different recordings. Admit one
        // offline decoder at a time and always let live audio enter immediately.
        while !live && speechCount > 0 { try await Task.sleep(for: .milliseconds(200)) }
        try Task.checkCancellation()
        speechCount += 1
    }
    func endSpeech() { speechCount = max(0, speechCount - 1) }

    func memoryWarning() {
        recovery?.cancel()
        recovering = true
        Task { await DocumentRasterizer.shared.releasePDF() }
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.recovering = false
        }
    }

    private var load: Load {
        let system = ProcessInfo.processInfo
        return Load(writing: writers.allObjects.contains { $0.trackingInput } || ContinuousClock.now < settleUntil,
                    speech: speechCount > 0, capturing: voices.allObjects.contains { $0.capturing },
                    lowPower: system.isLowPowerModeEnabled || UserDefaults.standard.bool(forKey: "lowPower"),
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
                if current.hot || current.lowPower || current.capturing {
                    try await Task.sleep(for: .milliseconds(current.hot ? 200 : 50))
                }
                return
            }
            try await Task.sleep(for: .milliseconds(current.capturing ? 500 : 120))
        }
    }
}

import AVFoundation
import SwiftUI

/// Speech is local and opt-in. Only the view's actor owns playback and UI state.
@MainActor
final class TutorSpeech: ObservableObject {
    private struct Playback {
        let token: UUID
        let utterance: AVSpeechUtterance
        // The synthesizer's delegate reference is weak.
        let delegate: TutorSpeechDelegate
    }

    @Published private(set) var current: UUID?
    private var synthesizer: AVSpeechSynthesizer?
    private var active: Playback?

    #if DEBUG && targetEnvironment(simulator)
    // A synthetic answer can stay active without depending on installed voices.
    var heldTurn: UUID?
    private(set) var stopCount = 0
    private var cancelledCompletion: (@MainActor @Sendable () -> Void)?
    #endif

    func read(_ text: String, id: UUID) {
        stop()
        let voice = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = voice
        let utterance = AVSpeechUtterance(string: text)
        let language = Tutor.language == "en" ? "en-US" : (Tutor.language == "zh-Hant" ? "zh-TW" : "zh-CN")
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        let token = UUID()
        let delegate = TutorSpeechDelegate(utterance: ObjectIdentifier(utterance)) { [weak self] in
            self?.completed(token)
        }
        active = Playback(token: token, utterance: utterance, delegate: delegate)
        voice.delegate = delegate
        current = id
        #if DEBUG && targetEnvironment(simulator)
        if heldTurn == id {
            // Deliver the previous delegate's cancellation after the next read has begun.
            cancelledCompletion?()
            cancelledCompletion = nil
            return
        }
        #endif
        voice.speak(utterance)
    }

    func pauseLive(_ pause: Bool) {
        if pause { synthesizer?.pauseSpeaking(at:.immediate) }
        else { synthesizer?.continueSpeaking() }
    }

    func stop() {
        #if DEBUG && targetEnvironment(simulator)
        if let heldTurn, heldTurn == current, let active {
            stopCount += 1
            cancelledCompletion = active.delegate.completion
        }
        #endif
        resetPlayback()
        synthesizer?.stopSpeaking(at: .immediate)
    }

    private func completed(_ token: UUID) {
        // A callback queued before a stop/restart must not clear the new utterance,
        // even when the user starts reading the very same answer again.
        guard active?.token == token else { return }
        resetPlayback()
    }

    private func resetPlayback() {
        synthesizer?.delegate = nil
        active = nil
        current = nil
    }
}

/// AVFoundation can call its Sendable delegate off the main actor. The
/// callback checks identity where the utterance is alive, then sends only the
/// immutable completion closure. It never transfers an AVFoundation object.
private final class TutorSpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    private let utterance: ObjectIdentifier
    let completion: @MainActor @Sendable () -> Void

    init(utterance: ObjectIdentifier, completion: @escaping @MainActor @Sendable () -> Void) {
        self.utterance = utterance
        self.completion = completion
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    private func completed(_ utterance: AVSpeechUtterance) {
        guard ObjectIdentifier(utterance) == self.utterance else { return }
        Task { @MainActor [completion] in completion() }
    }
}

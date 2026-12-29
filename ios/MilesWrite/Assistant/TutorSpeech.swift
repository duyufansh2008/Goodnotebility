import AVFoundation
import SwiftUI
import os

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
    var onMeter: (@MainActor (Double?) -> Void)?
    var onSystemVoice: (@MainActor () -> Void)?
    var onFinished: (@MainActor () -> Void)?
    private(set) var deliveredParts = [String]()
    private var synthesizer: AVSpeechSynthesizer?
    private var active: Playback?
    private var narration: Task<Void,Never>?
    private var player: AVAudioPlayer?
    private var paused = false
    private var resumePlayer = false

    #if DEBUG && targetEnvironment(simulator)
    // A synthetic answer can stay active without depending on installed voices.
    var heldTurn: UUID?
    private(set) var stopCount = 0
    private var cancelledCompletion: (@MainActor @Sendable () -> Void)?
    #endif

    func read(_ text: String, id: UUID, live: LiveNarration? = nil,
              preview: LiveVoicePreview = .lesson,
              previewFailure: (@MainActor () -> Void)? = nil) {
        stop()
        deliveredParts = []
        current = id
        guard let selected = live?.resolved(text) else {
            system(text,id:id,language:nil)
            return
        }
        let choice = UserDefaults.standard.string(forKey:LiveNarration.mandarinKey) ?? ""
        let useSystem = preview == .system || (selected == .zh && !choice.isEmpty && previewFailure == nil)
        let downloaded = selected.pack.installed && !useSystem
        if !downloaded {
            if !useSystem, let previewFailure { resetPlayback(); previewFailure(); return }
            guard onMeter != nil else {
                system(LiveNarration.spokenText(text,language:selected),id:id,language:selected.locale)
                return
            }
            onSystemVoice?()
        }
        let original = selected.clauses(text)
        let parts = preview == .original ? original : original.map { LiveNarration.spokenText($0,language:selected) }
        guard !parts.isEmpty else { resetPlayback(); return }
        narration = Task { [weak self] in
            func render(_ part:String) -> Task<Data?,Never> {
                Task {
                    if downloaded { return await LiveVoiceEngine.shared.render(part,language:selected) }
                    return await LiveSystemAudio.render(part,locale:selected.locale)
                }
            }
            var pending = render(parts[0])
            defer { pending.cancel() }
            for i in parts.indices {
                let scheduled = pending
                let audio = await withTaskCancellationHandler(operation:{ await scheduled.value },
                                                               onCancel:{ scheduled.cancel() })
                guard let self, !Task.isCancelled, self.current == id else { return }
                while self.paused {
                    do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
                }
                guard !Task.isCancelled, self.current == id else { return }
                guard let audio, let player = try? AVAudioPlayer(data:audio), player.play() else {
                    if let previewFailure { self.resetPlayback(); previewFailure(); return }
                    self.system(parts[i...].joined(separator:" "),id:id,language:selected.locale)
                    return
                }
                if downloaded && i == 0 { BoardSignposts.work.emitEvent("Live pack playback started") }
                player.isMeteringEnabled = self.onMeter != nil
                self.player = player
                if i + 1 < parts.count {
                    let next = parts[i+1]
                    pending = render(next)
                }
                while player.isPlaying || self.paused {
                    if player.isPlaying, let report = self.onMeter {
                        player.updateMeters()
                        report(Self.amplitude(player.averagePower(forChannel:0)))
                    }
                    do { try await Task.sleep(for:.milliseconds(35)) } catch { return }
                }
                guard !Task.isCancelled, self.current == id else { return }
                self.onMeter?(nil)
                self.deliveredParts.append(original[i])
                self.player = nil
            }
            guard !Task.isCancelled, let self, self.current == id else { return }
            self.resetPlayback()
        }
    }

    static func amplitude(_ decibels:Float) -> Double {
        min(1,max(0,(Double(decibels)+54)/48))
    }

    static func systemVoice(locale:String) -> AVSpeechSynthesisVoice? {
        let choices = locale == "zh-HK" ? ["zh-HK","yue-HK"] : [locale]
        let installed = AVSpeechSynthesisVoice.speechVoices().filter { choices.contains($0.language) }
        if locale == "zh-CN", let id = UserDefaults.standard.string(forKey:LiveNarration.mandarinKey),
           let voice = installed.first(where:{ $0.identifier == id }) { return voice }
        return installed.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language:locale)
    }

    private func system(_ text: String,id: UUID,language locale: String?) {
        onSystemVoice?()
        let voice = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = voice
        let utterance = AVSpeechUtterance(string: text)
        let language = Tutor.language == "en" ? "en-US" : (Tutor.language == "zh-Hant" ? "zh-TW" : "zh-CN")
        if let locale {
            utterance.voice = Self.systemVoice(locale:locale)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        } else { utterance.voice = AVSpeechSynthesisVoice(language:language) }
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
        guard paused != pause else { return }
        paused = pause
        if pause {
            resumePlayer = player?.isPlaying == true
            player?.pause()
            synthesizer?.pauseSpeaking(at:.immediate)
        } else {
            if resumePlayer { player?.play() }
            resumePlayer = false
            synthesizer?.continueSpeaking()
        }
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
        narration?.cancel()
        narration = nil
        player?.stop()
        player = nil
        paused = false
        resumePlayer = false
        synthesizer?.delegate = nil
        active = nil
        let finished = current != nil
        current = nil
        if finished { onFinished?() }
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

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard ObjectIdentifier(utterance) == self.utterance else { return }
        BoardSignposts.work.emitEvent("Tutor system playback started")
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

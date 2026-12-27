import AVFoundation
import SwiftUI

/// Device-only audio stream. No saved recording, no automatic submission.
@MainActor
final class TutorDictation: ObservableObject {
    @Published var active = false
    @Published var listening = false
    @Published var caption = ""
    private var token: UUID?
    private var recognition: Task<Void,Never>?
    private var audio: AudioCapture?
    private weak var session: RecordingSession?
    private var hasAudioSession = false

    #if DEBUG && targetEnvironment(simulator)
    private var example = 0
    #endif
    func begin(_ voice: RecordingSession,
               liveMeter: (@MainActor @Sendable (Double, UInt8) -> Void)? = nil,
               preparation: (@MainActor @Sendable (String) -> Void)? = nil,
               partial: (@MainActor @Sendable (String) -> Void)? = nil,
               completion: @escaping (String) -> Void, failed: @escaping (String) -> Void) {
        guard !active else { return }
        guard !voice.locked, !voice.playing else {
            failed(String(localized:"请先结束录音或播放。", table: "Assistant"))
            return
        }
        let id = UUID()
        token = id
        active = true
        session = voice
        voice.dictating = true
        #if DEBUG && targetEnvironment(simulator)
        if PaperUIRelay.book != nil, let liveMeter {
            let phrases = ["你给我讲一下这道题该怎么做吧。","好，那你帮我看下上一页吧，我记得上一页有个类似的题目。","那还有什么吗？再给我出一道题呗。","不不不，那你给我在下面新开一页再给我写道题。"]
            listening = true
            recognition = Task { [weak self] in
                guard let self, self.example < phrases.count else { return }
                let words = phrases[self.example]
                if self.example > 0 {
                    while self.listening && self.token == id { try? await Task.sleep(for:.milliseconds(40)) }
                }
                guard self.token == id else { return }
                for n in 1...words.count {
                    try? await Task.sleep(for:.milliseconds(55))
                    guard self.token == id else { return }
                    liveMeter(Double(n)*0.055,UInt8(n % 3 == 0 ? 165 : 74))
                    partial?(String(words.prefix(n)))
                }
                guard self.token == id else { return }
                self.example += 1
                self.cancel()
                completion(words)
            }
            return
        }
        #endif
        let engine = VoiceEngine.current
        let locale = voice.language
        recognition = Task { [weak self] in
            guard let self else { return }
            do {
                let granted = await AVAudioApplication.requestRecordPermission()
                try Task.checkCancellation()
                guard granted else { throw RecordingError("请在系统设置中允许 Goodnotebility 使用麦克风。") }
                if UIApplication.shared.applicationState == .inactive { try await Task.sleep(for:.milliseconds(350)) }
                guard self.token == id, UIApplication.shared.applicationState == .active else { throw CancellationError() }
                let scheduler = LocalWorkScheduler.shared
                try await scheduler.beginSpeech(live:true)
                defer { scheduler.endSpeech() }
                try Task.checkCancellation()
                let av = AVAudioSession.sharedInstance()
                try av.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP])
                try av.setActive(true)
                hasAudioSession = true
                let capture = AudioCapture(directory:FileManager.default.temporaryDirectory,saveAudio:false)
                let (samples, channel) = AsyncThrowingStream<[Float],Error>.makeStream(bufferingPolicy:.bufferingOldest(620))
                capture.speech = channel
                capture.onError = { message in channel.finish(throwing:RecordingError(message)) }
                capture.meter = { [weak self] elapsed,level in
                    Task { @MainActor in
                        guard let self, self.token == id else { return }
                        if let liveMeter { liveMeter(elapsed,level) }
                        else if elapsed >= 60 { self.finish() }
                    }
                }
                audio = capture
                try capture.start()
                listening = true
                let rows = try await SpeechNotes.recognize(.microphone(samples),engine:engine,locale:locale,
                    preparing:{ [weak self] message in
                        Task { @MainActor in
                            guard let self, self.token == id else { return }
                            self.caption = message
                            preparation?(message)
                        }
                    }) { [weak self] text in
                    Task { @MainActor in if self?.token == id { self?.caption = text; partial?(text) } }
                }
                try Task.checkCancellation()
                guard self.token == id else { return }
                let text = rows.map(\.display).joined(separator:" ").tutorTrim
                cancel()
                if !text.isEmpty { completion(text) } else { failed(String(localized:"没有识别到语音，请重试。", table: "Assistant")) }
            } catch {
                guard self.token == id else { return }
                cancel()
                if !(error is CancellationError) { failed(error.localizedDescription) }
            }
        }
    }

    func finish() {
        audio?.stop()
        audio = nil
        listening = false
        if hasAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
            hasAudioSession = false
        }
    }

    func cancel() {
        token = nil
        recognition?.cancel()
        recognition = nil
        finish()
        session?.dictating = false
        session = nil
        active = false
        caption = ""
    }
}

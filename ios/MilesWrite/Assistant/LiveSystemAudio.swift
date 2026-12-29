import AVFoundation
import os

/// Some installed voices expose PCM via write(_:toBufferCallback:). Keep a
/// single short clause in memory so it can use the same playback meter as
/// downloaded voices. Never capture the microphone or save a recording.
struct LiveSystemAudio: Sendable {
    private var rate = 0
    private var bytes = Data()

    mutating func append(_ buffer:AVAudioPCMBuffer) -> Bool {
        let format = buffer.format
        let count = Int(buffer.frameLength)
        guard format.channelCount == 1, (8000...96000).contains(format.sampleRate),
              rate == 0 || rate == Int(format.sampleRate), bytes.count+count*2 <= 4_000_000 else { return false }
        rate = Int(format.sampleRate)
        if let samples = buffer.int16ChannelData {
            bytes.append(contentsOf:UnsafeRawBufferPointer(start:samples[0],count:count*2))
        } else if let samples = buffer.floatChannelData {
            let pcm = UnsafeBufferPointer(start:samples[0],count:count).map { value -> Int16 in
                guard value.isFinite else { return 0 }
                return Int16(max(-1,min(1,value))*32767).littleEndian
            }
            pcm.withUnsafeBytes { bytes.append(contentsOf:$0) }
        } else { return false }
        return true
    }

    var wave:Data? {
        guard !bytes.isEmpty else { return nil }
        var data = Data("RIFF".utf8)
        func put<T:FixedWidthInteger>(_ number:T) {
            withUnsafeBytes(of:number.littleEndian) { data.append(contentsOf:$0) }
        }
        put(UInt32(36+bytes.count))
        data.append(contentsOf:"WAVEfmt ".utf8)
        put(UInt32(16))
        put(UInt16(1))
        put(UInt16(1))
        put(UInt32(rate))
        put(UInt32(rate*2))
        put(UInt16(2))
        put(UInt16(16))
        data.append(contentsOf:"data".utf8)
        put(UInt32(bytes.count))
        data.append(bytes)
        return data
    }

    @MainActor static func render(_ text:String,locale:String) async -> Data? {
        guard !Task.isCancelled, let voice = TutorSpeech.systemVoice(locale:locale) else { return nil }
        let utterance = AVSpeechUtterance(string:text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        let synthesizer = AVSpeechSynthesizer()
        let state = OSAllocatedUnfairLock(initialState:LiveSystemAudio())
        let (audio,continuation) = AsyncStream<Data>.makeStream()
        let timeout = Task {
            try await Task.sleep(for:.seconds(5))
            continuation.finish()
        }
        defer {
            timeout.cancel()
            synthesizer.stopSpeaking(at:.immediate)
        }
        synthesizer.write(utterance) { @Sendable buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { continuation.finish(); return }
            if pcm.frameLength <= 1 {
                if let wave = state.withLock({ $0.wave }) { continuation.yield(wave) }
                continuation.finish()
            } else if !state.withLock({ $0.append(pcm) }) {
                continuation.finish()
            }
        }
        for await wave in audio { return wave }
        return nil
    }
}

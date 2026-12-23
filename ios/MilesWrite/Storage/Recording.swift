import AVFoundation
import Accelerate
import CryptoKit
import Foundation

/// All times are seconds of captured audio. A pause never adds a gap.
struct Recording: Codable, Equatable {
    struct Clip: Codable, Equatable, Sendable {
        let duration: Double
        let audio: Data
        let digest: String
        private enum Keys: CodingKey { case duration, audio, file }
        static let folderKey = CodingUserInfoKey(rawValue: "bar.miles.recordingFolder")!
        #if DEBUG && targetEnvironment(simulator)
        struct VerifiedLocalReadProbe: Sendable {
            let expectedDigest: String
            let reached: @Sendable () -> Void
        }
        static let verifiedLocalReadProbeKey = CodingUserInfoKey(rawValue: "bar.miles.verifiedLocalAudioReadProbe")!
        #endif

        // Embedded audio is the portable representation. Only a trusted, app-owned
        // BoardStore can opt into external blobs, never a file supplied by a user.
        init(duration: Double, audio: Data) {
            self.duration = duration
            self.audio = audio
            digest = Self.checksum(audio)
        }

        private static func checksum(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let duration = try fields.decode(Double.self, forKey: .duration)
            if let key = try fields.decodeIfPresent(String.self, forKey: .file) {
                guard let root = decoder.userInfo[Self.folderKey] as? URL,
                      key.utf8.count == 64, key.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let file = root.appending(path: key + ".m4a")
                let meta = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard meta.isRegularFile == true, meta.isSymbolicLink != true,
                      let size = meta.fileSize, size <= 512 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
                self.init(duration: duration, audio: try Data(contentsOf: file, options: .mappedIfSafe))
                guard digest == key else { throw CocoaError(.fileReadCorruptFile) }
                #if DEBUG && targetEnvironment(simulator)
                if let probe = decoder.userInfo[Self.verifiedLocalReadProbeKey] as? VerifiedLocalReadProbe,
                   probe.expectedDigest == digest {
                    probe.reached()
                }
                #endif
            } else {
                self.init(duration: duration, audio: try fields.decode(Data.self, forKey: .audio))
            }
        }
        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(duration, forKey: .duration)
            if let root = encoder.userInfo[Self.folderKey] as? URL {
                let file = root.appending(path: digest + ".m4a")
                let meta = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                let matches: Bool
                if meta?.isRegularFile == true, meta?.isSymbolicLink == false, meta?.fileSize == audio.count,
                   let stored = try? Data(contentsOf: file, options: .mappedIfSafe) {
                    matches = Self.checksum(stored) == digest
                } else {
                    matches = false
                }
                if !matches {
                    // The name is only a promise. A previously mapped clip
                    // can also be invalid after an in-place modification.
                    guard Self.checksum(audio) == digest else { throw CocoaError(.fileReadCorruptFile) }
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try audio.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
                }
                try fields.encode(digest, forKey: .file)
            } else {
                try fields.encode(audio, forKey: .audio)
            }
        }
        static func == (a: Self, b: Self) -> Bool {
            a.duration == b.duration && a.digest == b.digest
        }
    }
    struct Cue: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var time: Double
        var text: String
        var edited: String?
        var display: String { edited ?? text }
    }
    var clips: [Clip] = []
    var peaks: [UInt8] = []
    var marks: [Double] = []
    var ink: [String: Double] = [:]
    var transcript: [Cue] = []
    var summary: [Cue] = []
    var generated = false
    var take: String?
    var partial = false
    var locked = false
    var duration: Double { clips.reduce(0) { $0 + $1.duration } }
    var valid: Bool {
        let length = duration
        let inRange: (Double) -> Bool = { (0...length).contains($0) }
        guard !clips.isEmpty, clips.count <= 2048, length.isFinite, (0...86400).contains(length),
              clips.allSatisfy({ $0.duration > 0 && $0.audio.count > 12 && $0.audio[4..<8].elementsEqual("ftyp".utf8) }),
              clips.reduce(0, { $0 + $1.audio.count }) <= 512 * 1024 * 1024,
              peaks.count <= 1_000_000, ink.count <= 500_000, marks.count <= 10000,
              ink.allSatisfy({ $0.key.utf8.count <= 128 && inRange($0.value) }),
              marks.allSatisfy(inRange) else { return false }
        for rows in [transcript, summary] {
            guard rows.count <= 100000, Set(rows.map(\.id)).count == rows.count,
                  rows.allSatisfy({ inRange($0.time) && $0.text.utf8.count <= 65536 && $0.display.utf8.count <= 65536 })
            else { return false }
        }
        return true
    }

    /// The playback cursor stays exactly where the scalar scan would stop.
    /// A failed block is rescanned in time order, so the first audible peak wins.
    static func firstAudiblePeak(in peaks: [UInt8], from start: Int) -> Int {
        let audible: UInt8 = 13
        guard peaks.indices.contains(start), peaks[start] < audible else { return start }
        var index = start + 1
        let lanes = MemoryLayout<SIMD16<UInt8>>.size
        if peaks.count - index >= lanes {
            peaks.withUnsafeBytes { bytes in
                while bytes.count - index >= lanes {
                    // UInt8 peaks occupy consecutive bytes. No alignment or padding is assumed at the cursor.
                    let block = bytes.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self)
                    guard block.max() < audible else { break }
                    index += lanes
                }
            }
        }
        while index < peaks.count && peaks[index] < audible { index += 1 }
        return index
    }

    static func clock(_ seconds: Double) -> String {
        let t = Int(min(86400, max(0, seconds)))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t/3600, t/60%60, t%60)
                         : String(format: "%02d:%02d", t/60, t%60)
    }
}

struct RecordingError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { NSLocalizedString(message, comment: "") }
}

/// Classifies recording write failures with the same rules as canvas saves, so
/// a full disk or read-only location always produces an actionable message
/// instead of a system error description. Explicit RecordingError text already
/// carries a user-facing explanation and is kept verbatim.
enum RecordingFailure: Equatable {
    case space, access, conflict, other

    init(_ error: Error) {
        if error is BoardStore.SaveConflict { self = .conflict; return }
        var value = error as NSError
        for _ in 0..<4 {
            if value.domain == NSCocoaErrorDomain {
                switch CocoaError.Code(rawValue: value.code) {
                case .fileWriteOutOfSpace: self = .space; return
                case .fileWriteNoPermission, .fileWriteVolumeReadOnly: self = .access; return
                default: break
                }
            } else if value.domain == NSPOSIXErrorDomain {
                if value.code == Int(ENOSPC) { self = .space; return }
                if [Int(EACCES), Int(EPERM), Int(EROFS)].contains(value.code) { self = .access; return }
            }
            guard let next = value.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            value = next
        }
        self = .other
    }

    var guidance: String {
        switch self {
        case .space: return String(localized: "本机空间不足。请保留当前笔记，腾出空间后重试。", table: "Recording")
        case .access: return String(localized: "目前无法写入录音文件。请恢复文件写入权限后重试。", table: "Recording")
        case .conflict: return String(localized: "原件已更改，未覆盖原件。请把当前修改另存为副本。", table: "Recording")
        case .other: return String(localized: "录音操作没有完成。请不要退出应用，稍后重试。", table: "Recording")
        }
    }

    static func message(_ error: Error) -> String {
        if let recording = error as? RecordingError { return recording.localizedDescription }
        return RecordingFailure(error).guidance
    }
}

/// Transfer only a newly allocated deep copy to the one capture-queue block.
/// The tap-owned buffer never escapes and no PCM copy is read or mutated on
/// the producer after enqueueing. AVAudioFormat is immutable.
private final class QueuedRecordingPCM: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer

    private init?(copying source: AVAudioPCMBuffer, format: AVAudioFormat) {
        let frames = source.frameLength
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let input = source.floatChannelData, let output = copy.floatChannelData else { return nil }
        copy.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            output[channel].update(from: input[channel], count: Int(frames))
        }
        buffer = copy
    }

    static func enqueueCopy(of source: AVAudioPCMBuffer, format: AVAudioFormat, on queue: DispatchQueue,
                            consume: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> Bool {
        guard let packet = QueuedRecordingPCM(copying: source, format: format) else { return false }
        queue.async { consume(packet.buffer) }
        return true
    }
}

/// Capture-queue workspace, never a buffer pool for the microphone tap or speech stream.
/// The converter fills to capacity, so a larger cached buffer is not interchangeable.
final class RecordingOutputScratch {
    static let retainedFrameLimit: AVAudioFrameCount = 8192 // 32 KiB of mono Float32 samples.
    let format: AVAudioFormat
    private var retained: AVAudioPCMBuffer?

    init(format: AVAudioFormat) { self.format = format }

    func prepare(capacity: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        if let retained, retained.frameCapacity == capacity {
            retained.frameLength = 0
            return retained
        }
        guard let fresh = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        fresh.frameLength = 0
        // Unusual callback sizes still get exactly their original capacity, but aren't pinned.
        if capacity <= Self.retainedFrameLimit { retained = fresh }
        return fresh
    }

    func reset() { retained = nil }
}

/// The input tap only copies a buffer. Conversion, AAC and file I/O run on the
/// serial capture queue. Recognition has a separate, bounded consumer.
final class AudioCapture: @unchecked Sendable {
    static let rate = 16000.0
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "bar.miles.record", qos: .userInitiated)
    private let pending = DispatchSemaphore(value: 40)
    private let outputScratch = RecordingOutputScratch(format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!)
    private var converter: AVAudioConverter?
    private var file: AVAudioFile?
    private var frames = 0
    private var segmentStart = 0
    private var index = 0
    private var failed = false
    private var tapped = false
    let directory: URL
    var meter: (@Sendable (Double, UInt8) -> Void)?
    var onError: (@Sendable (String) -> Void)?
    var speech: AsyncThrowingStream<[Float], Error>.Continuation?

    private let frameLimit: Int
    static func frameBudget(existing: Double) -> Int {
        guard existing.isFinite else { return 0 }
        return Int((min(43200, max(0, 86400 - existing)) * rate).rounded(.down))
    }
    private let saveAudio: Bool
    init(directory: URL, existing: Double = 0, saveAudio: Bool = true) {
        self.saveAudio = saveAudio
        self.directory = directory
        frameLimit = Self.frameBudget(existing: existing)
    }

    func start() throws {
        if saveAudio {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        }
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, !format.isInterleaved, format.commonFormat == .pcmFormatFloat32,
              let converter = AVAudioConverter(from: format, to: outputScratch.format)
        else { throw RecordingError("麦克风暂不可用") }
        self.converter = converter
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format) { [weak self] buffer, _ in
            guard let self else { return }
            guard self.pending.wait(timeout: .now()) == .success else {
                self.queue.async { self.fail(String(localized: "录音写入跟不上，已保留已录部分。", table: "Recording")) }
                return
            }
            let enqueued = QueuedRecordingPCM.enqueueCopy(of: buffer, format: format, on: self.queue) { copy in
                defer { self.pending.signal() }
                do { try self.consume(copy) } catch { self.fail(RecordingFailure.message(error)) }
            }
            if !enqueued {
                self.pending.signal()
                self.queue.async { self.fail(String(localized: "无法读取麦克风", table: "Recording")) }
            }
        }
        tapped = true
        engine.prepare()
        try engine.start()
    }

    private func fail(_ message: String) {
        if !failed { failed = true; onError?(message) }
    }

    private func consume(_ input: AVAudioPCMBuffer) throws {
        guard !failed, let converter else { return }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * Self.rate / input.format.sampleRate)) + 64
        guard let output = outputScratch.prepare(capacity: capacity) else { throw CocoaError(.fileWriteUnknown) }
        var sent = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if sent { state.pointee = .noDataNow; return nil }
            sent = true
            state.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard result != .error else { throw RecordingError("音频转换失败") }
        output.frameLength = min(output.frameLength, AVAudioFrameCount(max(0, frameLimit - frames)))
        guard output.frameLength > 0, let floats = output.floatChannelData else { return }
        if saveAudio && file == nil {
            let url = directory.appendingPathComponent(String(format: "%05d.m4a", index))
            file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000
            ])
            index += 1
            segmentStart = frames
        }
        try file?.write(from: output)
        let samples = UnsafeBufferPointer(start: floats[0], count: Int(output.frameLength))
        frames += samples.count
        if frames - segmentStart >= (index == 1 ? 5 : 45) * 16000 { file = nil }
        var peak: Float = 0
        vDSP_maxmgv(floats[0], 1, &peak, vDSP_Length(samples.count))
        meter?(Double(frames) / Self.rate, UInt8(min(255, sqrt(peak) * 255)))
        if let speech, case .dropped = speech.yield(Array(samples)) {
            speech.finish(throwing: RecordingError("实时转写暂时跟不上，录音仍在保存。结束后可重新转写。"))
            self.speech = nil
        }
        if frames >= frameLimit {
            fail(frameLimit == Self.frameBudget(existing: 0) ?
                String(localized: "已连续录制 12 小时，请开始下一条录音。", table: "Recording") :
                String(localized: "当前录音已达上限，请开始新录音。"))
        }
    }

    func pause() { engine.pause() }
    func resume() throws { try engine.start() }
    func stop() {
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        engine.stop()
        queue.sync { file = nil; speech?.finish(); speech = nil; outputScratch.reset() }
    }

    static func clips(in folder: URL) throws -> [Recording.Clip] {
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var result = [Recording.Clip]()
        for url in urls {
            // A terminated app can leave the last AAC container unfinished.
            guard let file = try? AVAudioFile(forReading: url), file.length > 0 else {
                if url == urls.last { break }
                throw CocoaError(.fileReadCorruptFile)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            result.append(.init(duration: Double(file.length) / file.processingFormat.sampleRate, audio: data))
        }
        return result
    }
}

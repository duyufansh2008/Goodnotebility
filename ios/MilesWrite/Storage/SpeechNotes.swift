import AVFoundation
import CryptoKit
import Darwin
import Speech
import SherpaOnnx

enum VoiceEngine: String, CaseIterable, Sendable {
    case automatic, apple, xasr
    var label: String {
        switch self {
        case .automatic: return "自动"
        case .apple: return "Apple 设备端"
        case .xasr: return "X-ASR INT8"
        }
    }
    static var current: Self { Self(rawValue: UserDefaults.standard.string(forKey: "recording.engine") ?? "") ?? .automatic }
}

/// Only installed, sandbox-owned acoustic models. Download publication has its own path.
struct XASRModelFile {
    static let directory = "Speech/XASR-480ms-v1"
    static let chunkSize = 256 * 1024
    let name: String
    var support: URL = .applicationSupportDirectory

    struct Version: Equatable {
        private let info: stat

        init?(_ fd: Int32) {
            var value = stat()
            guard fstat(fd, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
                  value.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            info = value
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            let a = lhs.info, b = rhs.info
            return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_gen == b.st_gen &&
                a.st_size == b.st_size &&
                a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
                a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
        }

        var size: Int64 { info.st_size }
    }

    private func descriptor(_ flags: Int32) -> Int32 {
        // The system path may legitimately contain /var. Do not follow links in
        // any component of the app-owned relative path below Application Support.
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else { return -1 }
        let root = Darwin.open(support.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return -1 }
        defer { _ = Darwin.close(root) }
        return openat(root, Self.directory + "/" + name, flags | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    private func namedVersion() -> Version? {
        let fd = descriptor(O_EVTONLY)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }
        return Version(fd)
    }

    func stillNames(_ version: Version) -> Bool { namedVersion() == version }

    func verified(bytes: Int, digest: String) throws -> Version? {
        try Task.checkCancellation()
        guard bytes > 0, let version = namedVersion(), version.size == Int64(bytes) else { return nil }
        let fd = descriptor(O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }
        guard Version(fd) == version else { return nil }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: min(bytes, Self.chunkSize))
        let complete = try buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var remaining = bytes
            while remaining > 0 {
                try Task.checkCancellation()
                let count = Darwin.read(fd, base, min(remaining, raw.count))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                remaining -= count
            }
            return true
        }
        try Task.checkCancellation()
        guard complete, Version(fd) == version,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest,
              stillNames(version) else { return nil }
        return version
    }
}

enum XASR {
    static let folder = URL.applicationSupportDirectory.appending(path: XASRModelFile.directory)
    static let files: [(String, Int, String)] = [
        ("tokens.txt", 58806, "b818a60878b9aae978cbb8ad594acbd403d76d1af2e31ef4197c84e2dbdba27c"),
        ("decoder.onnx", 11309084, "a1cbc9eac2d5e3fb6617a218c67ad6daaa7f4e0fd225f08b2c22ab0413c8c257"),
        ("joiner.int8.onnx", 2581422, "aedb7fa697b2ab43f20499826fff7c997eea7d67db77be97769aeeeb726e63b3"),
        ("encoder.int8.onnx", 155278641, "908596dcc137a73b95be908ca55e88caa1b3dbbe8027c171615f4b0609c5eb1e")
    ]
    static var installed: Bool {
        files.allSatisfy { name, bytes, _ in
            (try? folder.appending(path: name).resourceValues(forKeys: [.fileSizeKey]).fileSize) == bytes
        }
    }
    static func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let base = "https://huggingface.co/lorneluo/sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05/resolve/4b86b17a5b96dcf6026a73e2239271faa9d6f5df/"
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let total = Double(files.reduce(0) { $0 + $1.1 })
        var offset = 0
        for (name, bytes, hash) in files {
            try Task.checkCancellation()
            let url = directory.appending(path: name)
            if !verified(url, bytes, hash) {
                let remote = URL(string: base + name)!
                let tmp: URL
                let group = "group.bar.miles.MilesWrite"
                let prior = offset
                var asset: URL?
                if bytes >= 8 * 1024 * 1024,
                   FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
                    asset = try? await SpeechAssetDownload.shared.fetch(remote, bytes: bytes, group: group) { received in
                        progress(min(1, (Double(prior) + Double(received)) / total))
                    }
                }
                if let asset { tmp = asset }
                else {
                    try Task.checkCancellation()
                    let transfer = DownloadProgress(before: offset, total: total, progress: progress)
                    let (download, response) = try await URLSession.shared.download(from: remote, delegate: transfer)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        try? FileManager.default.removeItem(at: download)
                        throw RecordingError("语音包下载或校验失败，请重试。")
                    }
                    tmp = download
                }
                defer { try? FileManager.default.removeItem(at: tmp) }
                guard verified(tmp, bytes, hash) else { throw RecordingError("语音包下载或校验失败，请重试。") }
                try Task.checkCancellation()
                try Data(contentsOf: tmp, options: .mappedIfSafe).write(to: url, options: .atomic)
            }
            offset += bytes
            progress(Double(offset)/total)
        }
    }
    private static func verified(_ url: URL, _ bytes: Int, _ hash: String) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count == bytes else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == hash
    }
    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate {
        let before: Int
        let total: Double
        let progress: @Sendable (Double) -> Void
        init(before: Int, total: Double, progress: @escaping @Sendable (Double) -> Void) {
            self.before = before; self.total = total; self.progress = progress
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            progress(min(1, (Double(before) + Double(totalBytesWritten)) / total))
        }
    }

    static func recognize(_ source: SpeechSamples, ready: (@MainActor @Sendable () throws -> Void)? = nil, caption: @escaping @Sendable (String) -> Void) async throws -> [Recording.Cue] {
        let invalidPack = RecordingError("请前往「设置 → 性能」下载 X-ASR INT8 语音包。")
        var proofs: [(XASRModelFile, XASRModelFile.Version)] = []
        for (name, bytes, digest) in files {
            let file = XASRModelFile(name: name)
            guard let version = try file.verified(bytes: bytes, digest: digest) else { throw invalidPack }
            proofs.append((file, version))
        }
        func path(_ name: String) -> String { folder.appending(path: name).path }
        let transducer = sherpaOnnxOnlineTransducerModelConfig(encoder: path("encoder.int8.onnx"),
                                                               decoder: path("decoder.onnx"), joiner: path("joiner.int8.onnx"))
        let model = sherpaOnnxOnlineModelConfig(tokens: path("tokens.txt"), transducer: transducer)
        var config = sherpaOnnxOnlineRecognizerConfig(featConfig: sherpaOnnxFeatureConfig(), modelConfig: model,
                                                       enableEndpoint: true, rule3MinUtteranceLength: 12)
        // The native runtime opens paths, not our descriptors. Recheck all four names
        // immediately before handing off; never cache a proof across recognitions.
        try Task.checkCancellation()
        guard proofs.allSatisfy({ $0.0.stillNames($0.1) }) else { throw invalidPack }
        let decoder = SherpaOnnxRecognizer(config: &config)
        var cues = [Recording.Cue]()
        var frames = 0
        var start = 0
        var previous = ""
        func read(final: Bool) {
            while decoder.isReady() { decoder.decode() }
            let result = decoder.getResult()
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text != previous { previous = text; caption(text) }
            if final || decoder.isEndpoint() {
                if !text.isEmpty {
                    let offset = Double(start) / AudioCapture.rate + Double(result.timestamps.first ?? 0)
                    cues.append(.init(time: max(0, offset), text: text))
                }
                previous = ""
                start = frames
                if !final { decoder.reset() }
            }
        }
        try await ready?()
        try await source.consume { samples in
            decoder.acceptWaveform(samples: samples)
            frames += samples.count
            read(final: false)
        }
        decoder.acceptWaveform(samples: [Float](repeating: 0, count: 12800))
        decoder.inputFinished()
        read(final: true)
        return cues
    }
}

enum SpeechSamples: Sendable {
    case microphone(AsyncThrowingStream<[Float], Error>)
    case files([Recording.Clip])

    func consume(_ handle: ([Float]) async throws -> Void) async throws {
        switch self {
        case .microphone(let input):
            for try await samples in input {
                try Task.checkCancellation()
                try await handle(samples)
            }
        case .files(let clips):
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            for clip in clips {
                try await LocalWorkScheduler.shared.checkpoint(.recordedSpeech)
                try clip.audio.write(to: url, options: [.atomic, .completeFileProtection])
                let file = try AVAudioFile(forReading: url)
                guard file.processingFormat.sampleRate == AudioCapture.rate,
                      let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8000)
                else { throw RecordingError("不支持此录音格式") }
                while file.framePosition < file.length {
                    try await LocalWorkScheduler.shared.checkpoint(.recordedSpeech)
                    try file.read(into: buffer, frameCount: 8000)
                    guard buffer.frameLength > 0, let samples = buffer.floatChannelData else { break }
                    try await handle(Array(UnsafeBufferPointer(start: samples[0], count: Int(buffer.frameLength))))
                }
            }
        }
    }
}

enum SpeechNotes {
    static func recognize(_ source: SpeechSamples, engine: VoiceEngine, locale: Locale,
                          ready: (@MainActor @Sendable () throws -> Void)? = nil,
                          preparing: (@Sendable (String) -> Void)? = nil,
                          caption: @escaping @Sendable (String) -> Void) async throws -> [Recording.Cue] {
        if #available(iOS 26, *), engine != .xasr, SpeechTranscriber.isAvailable,
           let language = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: language, preset: .timeIndexedProgressiveTranscription)
            do {
                try await installSystem(module, caption: preparing ?? caption)
            } catch {
                try Task.checkCancellation()
                if engine == .automatic && XASR.installed { return try await XASR.recognize(source, ready:ready, caption: caption) }
                throw error
            }
            return try await apple(source, transcriber: module, ready:ready, caption: caption)
        }
        if engine == .apple { throw RecordingError("当前设备或语言不支持系统转写，请在「设置 → 性能」中选择 X-ASR INT8。") }
        return try await XASR.recognize(source, ready:ready, caption: caption)
    }

    @available(iOS 26, *)
    static func installSystem(_ module: SpeechTranscriber, caption: @escaping @Sendable (String) -> Void) async throws {
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            let progress = request.progress
            let meter = Task {
                while !Task.isCancelled {
                    caption(String(localized: "安装系统语音资源 · ", table: "Recording") + progress.fractionCompleted.formatted(.percent))
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { break }
                }
            }
            defer { meter.cancel() }
            try await request.downloadAndInstall()
        }
    }

    @available(iOS 26, *)
    static func apple(_ source: SpeechSamples, transcriber: SpeechTranscriber,
                      ready: (@MainActor @Sendable () throws -> Void)? = nil,
                      caption: @escaping @Sendable (String) -> Void) async throws -> [Recording.Cue] {
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let mono = AVAudioFormat(standardFormatWithSampleRate: AudioCapture.rate, channels: 1),
              let converter = AVAudioConverter(from: mono, to: format) else { throw RecordingError("系统音频格式不可用") }
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(32))
        let results = Task { () throws -> [Recording.Cue] in
            var lines = [Recording.Cue]()
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                caption(text)
                if result.isFinal { lines.append(.init(time: max(0, result.range.start.seconds), text: text)) }
            }
            return lines
        }
        do {
            try await analyzer.start(inputSequence: stream)
            try await ready?()
            try await source.consume { samples in
                guard let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(samples.count)),
                      let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(samples.count) * format.sampleRate / AudioCapture.rate) + 64)
                else { throw RecordingError("无法分配音频缓冲区") }
                input.frameLength = input.frameCapacity
                samples.withUnsafeBufferPointer { p in
                    if let base = p.baseAddress { input.floatChannelData?[0].update(from: base, count: p.count) }
                }
                var used = false
                var error: NSError?
                converter.convert(to: output, error: &error) { _, state in
                    if used { state.pointee = .noDataNow; return nil }
                    state.pointee = .haveData; used = true; return input
                }
                if let error { throw error }
                let packet = AnalyzerInput(buffer: output)
                while case .dropped = feed.yield(packet) { try await Task.sleep(for: .milliseconds(30)) }
            }
            feed.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await results.value
        } catch {
            feed.finish(); results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    @MainActor
    static func summarize(_ rows: [Recording.Cue], account: CloudAccount, recording: String,
                          local: Bool, refresh: Bool, progress: (Int, Int) throws -> Void) async throws -> [Recording.Cue] {
        let route = try local ? nil : TutorRoute(account: account)
        let language = Tutor.language
        let chapters = try await RecordingHighlights.chapters(rows)
        var result = [Recording.Cue]()
        let cache = HighlightCache.shared
        if route != nil { await cache.prune() }
        for (index, chapter) in chapters.enumerated() {
            try Task.checkCancellation()
            try await LocalWorkScheduler.shared.checkpoint(.summary)
            try progress(index + 1, chapters.count)
            guard let route else {
                result += try await chapter.local()
                continue
            }
            try route.check(account)
            let text = chapter.prompt
            let scope = [route.scope, route.providerID, language, recording, String(index)]
            let lookup = await cache.lookup(scope, text: text, reuseReply: !refresh)
            if let cached = lookup.reply, let points = try? chapter.resolve(cached) {
                result += points
                continue
            }
            let body: TutorJSON = [
                "protocol": "chatkit", "recordingSummary": true, "canvasActions": false,
                "threadId": UUID().uuidString.lowercased(), "language": language,
                "history": [[String: String]](), "study": text,
                "question": try TutorPrompts.text("recordTask", language: language)
            ]
            let reply = try await Tutor.stream(account: account, route: route, body: body) { _ in }
            try Task.checkCancellation()
            let points = try chapter.resolve(reply.answer)
            result += points
            await cache.save(reply.answer, at: lookup.key)
        }
        try route?.check(account)
        let combined = try await RecordingHighlights.combined(result)
        try Task.checkCancellation()
        try route?.check(account)
        return combined
    }
}

import SwiftUI
import AVFoundation

struct VoiceSettings: View {
    @ObservedObject var voice: RecordingSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { VoicePreferences(voice: voice) }
                .navigationTitle("录音设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { voice.error = ""; dismiss() } }
        }
    }
}

struct VoicePreferences: View {
    @ObservedObject var voice: RecordingSession
    @AppStorage("recording.engine") private var engine = VoiceEngine.automatic.rawValue
    @AppStorage("recording.language") private var language = "zh-CN"
    @AppStorage("recording.live") private var live = false
    @State private var interrupted = [URL]()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "录音与转写", table: "Recording")).font(.headline)
                .onAppear { interrupted = voice.interruptedFiles }
            if let take = voice.activeTakeForControls {
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        LiveRecordingCommands(voice: voice, take: take, paused: voice.paused)
                        Button {
                            voice.perform(.finish, for: take)
                        } label: { Text("结束录音", tableName: "Recording") }
                        .accessibilityIdentifier("capture-stop")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .buttonStyle(.borderless)
                } label: {
                    if voice.paused { Text("已暂停") } else { Text("正在录音") }
                }
            }
            Text("离开应用时默认暂停。开始录音后，可长按工具栏的停止按钮，选择锁屏或切换应用时继续录音。暂停、中断或结束后需重新开启。", tableName: "Recording")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !interrupted.isEmpty {
                DisclosureGroup("中断的原始录音") {
                    Text(String(localized: "这些片段可能无法播放，可导出原文件尝试恢复。", table: "Recording")).font(.footnote).foregroundStyle(.secondary)
                    ForEach(interrupted, id: \.self) { file in
                        ShareLink(item: file) {
                            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                            let name = file.lastPathComponent
                            Label(date.map { $0.formatted() + " · " + name } ?? name, systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            Picker("转写模型", selection: $engine) {
                ForEach(VoiceEngine.allCases, id: \.rawValue) { option in
                    Text(LocalizedStringKey(option.label)).tag(option.rawValue)
                }
            }
            .pickerStyle(.menu).accessibilityIdentifier("voice-engine")
            if engine != VoiceEngine.xasr.rawValue {
                Picker("系统识别语言", selection: $language) {
                    Text(String(localized: "普通话", table: "Recording")).tag("zh-CN")
                    Text(String(localized: "粵語", table: "Recording")).tag("zh-HK")
                    Text("English").tag("en-US")
                    Text(String(localized: "日本語")).tag("ja-JP")
                }.pickerStyle(.menu)
            }
            Toggle("实时字幕", isOn: $live)
            Text(String(localized: "录音结束后自动转写。自动模式优先使用 Apple 设备端模型，系统不支持时使用已下载的 X-ASR INT8。", table: "Recording"))
                .font(.footnote).foregroundStyle(.secondary)
            Divider()
            if let progress = voice.progress {
                ProgressView(value: progress) {
                    Text("X-ASR INT8 · " + progress.formatted(.percent.precision(.fractionLength(0))))
                }
                Button("取消下载") { voice.cancelDownload() }
            } else if voice.installed {
                Label("X-ASR INT8 已安装", systemImage: "checkmark.circle")
                Button("删除语音包", role: .destructive) {
                    voice.removeModel()
                    if !voice.installed && engine == VoiceEngine.xasr.rawValue { engine = VoiceEngine.automatic.rawValue }
                }.disabled(voice.locked)
            } else {
                Button("下载 X-ASR INT8 · 约 169 MB") { voice.install() }
                    .disabled(voice.locked).accessibilityIdentifier("download-xasr")
            }
            if !voice.error.isEmpty { Text(voice.error).font(.footnote).foregroundStyle(.red) }
        }
    }
}

enum VoiceFiles {
    static func export(_ note: Recording, ext: String) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        do {
            let url = folder.appending(path: "Recording." + ext)
            if ext == "m4a" {
                if note.clips.count == 1 { try note.clips[0].audio.write(to: url, options: .atomic) }
                else { try await render(note, from: 0, to: note.duration, url: url) }
            } else if ext == "srt" {
                try subtitles(note).write(to: url, atomically: true, encoding: .utf8)
            } else {
                let lines = note.transcript.map { row in
                    let time = Recording.clock(row.time)
                    return (ext == "md" ? "**\(time)**  " : time + "  ") + row.display
                }
                try lines.joined(separator: ext == "md" ? "\n\n" : "\n").write(to: url, atomically: true, encoding: .utf8)
            }
            return url
        } catch { try? FileManager.default.removeItem(at: folder); throw error }
    }

    /// Render an export-only timeline. Imported cues need not be stored in time
    /// order; sub-millisecond distinctions and a start at EOF cannot be
    /// represented as separate positive-length intervals in SRT.
    private static func subtitles(_ note: Recording) throws -> String {
        let cues = note.transcript
        guard !cues.isEmpty else { return "" }
        let duration = note.duration
        guard duration.isFinite, duration > 0, duration <= 86400,
              cues.allSatisfy({ (0...duration).contains($0.time) }) else {
            throw DocumentError.invalid
        }
        let limit = max(1, Int(duration * 1000))
        func start(_ index: Int) -> Int { min(Int(cues[index].time * 1000), limit - 1) }
        func stamp(_ ms: Int) -> String {
            String(format: "%02d:%02d:%02d,%03d", ms/3600000, ms/60000%60, ms/1000%60, ms%1000)
        }
        let order = cues.indices.sorted { a, b in
            cues[a].time == cues[b].time ? a < b : cues[a].time < cues[b].time
        }
        var result = "", first = 0, number = 1
        while first < order.count {
            let from = start(order[first])
            var next = first + 1
            while next < order.count && start(order[next]) == from { next += 1 }
            let to = next < order.count ? start(order[next]) : limit
            if first > 0 { result += "\n" }
            result += "\(number)\n\(stamp(from)) --> \(stamp(to))\n"
            // Simultaneous text is one multiline cue, never overlapping or lost.
            for position in first..<next { result += cues[order[position]].display; result += "\n" }
            first = next
            number += 1
        }
        return result
    }

    private static func render(_ note: Recording, from: Double, to: Double, url: URL) async throws {
        let mix = AVMutableComposition()
        guard let track = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw RecordingError("无法创建音轨") }
        var base = 0.0
        var tmp = [URL]()
        defer { for file in tmp { try? FileManager.default.removeItem(at: file) } }
        for clip in note.clips {
            defer { base += clip.duration }
            let lo = max(base,from), hi = min(to, base + clip.duration)
            guard hi > lo else { continue }
            let file = url.deletingLastPathComponent().appending(path: UUID().uuidString + ".m4a")
            tmp.append(file)
            try clip.audio.write(to: file, options: [.atomic, .completeFileProtection])
            let asset = AVURLAsset(url: file)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { throw RecordingError("音频片段无法读取") }
            let range = CMTimeRange(start: CMTime(seconds: lo-base, preferredTimescale: 16000),
                                    duration: CMTime(seconds: hi-lo, preferredTimescale: 16000))
            try track.insertTimeRange(range, of: source, at: mix.duration)
        }
        guard let session = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetAppleM4A)
        else { throw RecordingError("设备无法导出音频") }
        session.outputURL = url
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else { throw session.error ?? RecordingError("导出失败") }
    }

    static func slice(_ original: BoardBlock, from: Double, to: Double) async throws -> BoardBlock {
        guard let note = original.recording, to-from >= 0.2 else { throw RecordingError("请保留至少 0.2 秒") }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "clip.m4a")
        try await render(note, from: from, to: to, url: url)
        var data = Recording()
        data.clips = [.init(duration: to-from, audio: try Data(contentsOf: url))]
        data.marks = note.marks.filter { (from..<to).contains($0) }.map { $0-from }
        data.ink = note.ink.filter { (from..<to).contains($0.value) }.mapValues { $0-from }
        data.transcript = note.transcript.filter { (from..<to).contains($0.time) }.map {
            .init(time: $0.time-from, text: $0.text, edited: $0.edited)
        }
        let n = Double(note.peaks.count)
        let i = Int(n*from/note.duration), j = min(note.peaks.count, Int(n*to/note.duration))
        data.peaks = Array(note.peaks[i..<j])
        guard data.valid else { throw RecordingError("片段过大") }
        var copy = original
        copy.recording = data; copy.id = UUID().uuidString
        copy.title = original.title + " · " + Recording.clock(from) + "–" + Recording.clock(to)
        return copy
    }
}

struct AudioEditor: View {
    @ObservedObject var voice: RecordingSession
    @Environment(\.dismiss) private var dismiss
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var working = false
    @State private var problem = ""

    var body: some View {
        NavigationStack {
            Form {
                if let item = voice.item, let note = item.recording {
                    AudioWave(peaks: note.peaks, fraction: start/note.duration, marks: [end], duration: note.duration).frame(height: 50)
                    Text(String(localized: "开始 ", table: "Recording") + Recording.clock(start))
                    Slider(value: $start, in: 0...note.duration)
                    Text(String(localized: "结束 ", table: "Recording") + Recording.clock(end))
                    Slider(value: $end, in: 0...note.duration)
                    Button("保存选中范围的副本") { save(item, windows: [(start, end)]) }.disabled(end-start < 0.2)
                    Button("从开始位置分成两份") { save(item, windows: [(0, start),(start, note.duration)]) }
                        .disabled(start < 0.2 || note.duration-start < 0.2)
                    if working { ProgressView() }
                    if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
                }
            }.disabled(working).navigationTitle(Text("保留原件并另存", tableName: "Recording")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { dismiss() }.disabled(working) }
        }.onAppear { end = voice.note?.duration ?? 0; start = voice.elapsed }.interactiveDismissDisabled(working)
    }
    private func save(_ item: BoardBlock, windows: [(Double, Double)]) {
        working = true
        Task {
            defer { working = false }
            do {
                var copies = [BoardBlock]()
                for (lo, hi) in windows {
                    var copy = try await VoiceFiles.slice(item, from: lo, to: hi)
                    copy.frame = item.frame.offsetBy(dx: 0, dy: CGFloat(copies.count+1)*(item.frame.height+16))
                    copies.append(copy)
                }
                for copy in copies { voice.board?.change(copy.id, to: copy) }
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}

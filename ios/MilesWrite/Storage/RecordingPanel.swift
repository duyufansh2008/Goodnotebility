import SwiftUI
import AVFoundation
import PencilKit

struct AudioWave: View {
    let peaks: [UInt8]
    var fraction: Double = 0
    var live = false
    var marks: [Double] = []
    var duration = 0.0

    var body: some View {
        SwiftUI.Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let count = min(240, max(1, Int(size.width/3.5)))
            let step = size.width / CGFloat(count)
            let window = live ? min(count, peaks.count) : peaks.count
            let origin = peaks.count - window
            for i in 0..<count {
                let a = origin + window * i/count
                let b = min(peaks.count, max(a+1, origin + window * (i+1)/count))
                let amplitude = a < b ? CGFloat(peaks[a..<b].max() ?? 0)/255 : 0
                let h = min(size.height, max(2, amplitude * size.height * 1.55))
                let rect = CGRect(x: CGFloat(i)*step, y: (size.height-h)/2, width: step*0.6, height: h)
                let played = Double(i)/Double(count) < fraction
                context.fill(Path(roundedRect: rect, cornerRadius: 2),
                             with: .color(live ? .red : played ? .accentColor : .secondary.opacity(0.48)))
            }
            if duration > 0 {
                for t in marks {
                    let x = CGFloat(t/duration)*size.width
                    context.fill(Path(CGRect(x: x, y: 0, width: 2, height: size.height)), with: .color(.orange))
                }
            }
        }
    }
}

// The canvas owns positioning, rotation and touch conversion for this layer.
struct RecordingBlock: View {
    let item: BoardBlock
    @ObservedObject var voice: RecordingSession

    var body: some View {
        let capturing = voice.isCapturing(item.id)
        let active = voice.itemID == item.id
        // Read in this body before GeometryReader's deferred layout closure.
        let elapsed = capturing || (active && item.recording != nil) ? voice.displayElapsed : 0
        GeometryReader { geo in
            VStack(spacing: 5) {
                if capturing {
                    HStack {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        Text(voice.paused ? String(localized: "已暂停") : String(localized: "正在录音")).fontWeight(.medium)
                        if voice.permitsBackgroundCapture {
                            Image(systemName: "lock.fill")
                                .accessibilityLabel(Text("本次已开启后台录音", tableName: "Recording"))
                        }
                        Spacer()
                        if !voice.marks.isEmpty {
                            Label(String(voice.marks.count), systemImage: "bookmark.fill")
                        }
                    }
                    if voice.caption.isEmpty {
                        AudioWave(peaks: voice.livePeaks, live: true).frame(height: 38)
                    } else {
                        Text(voice.caption).font(.caption).lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    }
                    HStack(spacing: 0) {
                        Text(Recording.clock(elapsed)).monospacedDigit()
                        Spacer()
                        Image(systemName: "bookmark.fill").frame(width: 60)
                        Image(systemName: voice.paused ? "play.fill" : "pause.fill").frame(width: 60)
                        Image(systemName: "stop.circle.fill").foregroundStyle(.red).frame(width: 46)
                    }.font(.title3).frame(height: 38)
                } else if let note = item.recording {
                    HStack {
                        Image(systemName: "waveform.circle.fill").foregroundStyle(Color.accentColor)
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        Text(Recording.clock(note.duration)).font(.caption.monospacedDigit())
                    }
                    AudioWave(peaks: note.peaks, fraction: elapsed / note.duration, marks: note.marks,
                              duration: note.duration).frame(height: 38)
                    HStack(spacing: 34) {
                        Image(systemName: "gobackward.15")
                        Image(systemName: active && voice.playing ? "pause.fill" : "play.fill")
                        Image(systemName: "goforward.15")
                    }.font(.title3).frame(maxWidth: .infinity, minHeight: 38)
                    .overlay(alignment: .leading) { Text(Recording.clock(elapsed)).font(.caption.monospacedDigit()) }
                    .overlay(alignment: .trailing) {
                        if active && !voice.busy.isEmpty { ProgressView().controlSize(.small) }
                        else { Image(systemName: "text.alignleft").foregroundStyle(Color.accentColor) }
                    }
                }
            }
            .padding(.horizontal, 14).frame(width: 340, height: 126)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.28)))
            .scaleEffect(x: geo.size.width / 340, y: geo.size.height / 126, anchor: .topLeading)
        }
    }
}

struct RecordingPanel: View {
    @ObservedObject var voice: RecordingSession
    @ObservedObject var account: CloudAccount
    @Environment(\.scenePhase) private var phase
    @State private var detent = PresentationDetent.large

    var body: some View {
        Color.clear
            .sheet(isPresented: $voice.expanded) {
                RecordingDocument(voice: voice, account: account)
                    .presentationDetents([.medium, .large], selection: $detent)
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $voice.settings) { VoiceSettings(voice: voice) }
            .alert(String(localized: "录音已中断，当前已暂停", table: "Recording"), isPresented: Binding(
                get: { phase == .active && !account.workspaceLocked && voice.interruptedTake != nil &&
                    voice.error.isEmpty && !voice.settings && !voice.expanded },
                set: { if !$0 { voice.interruptedTake = nil } }
            ), presenting: voice.interruptedTake) { take in
                Button("继续录音") {
                    guard phase == .active, !account.workspaceLocked else { return }
                    voice.perform(.resume, for: take)
                }
                Button(role: .cancel) { } label: { Text("保持暂停", tableName: "Recording") }
            }
            .alert("录音笔记", isPresented: Binding(get: {
                !voice.error.isEmpty && !voice.expanded && !voice.settings
            }, set: { if !$0 { voice.error = "" } })) {
                Button("好", role: .cancel) {}
                Button("转写设置") { voice.settings = true }
            } message: { Text(voice.error) }
    }
}

/// Scoped to one presented reader; never sorts, copies cue payloads, or persists an index.
@MainActor
final class RecordingCueLookup {
    private var snapshot: [Recording.Cue] = []
    private var ordered = false

    func reset() {
        snapshot = []
        ordered = false
    }

    func row(in rows: [Recording.Cue], at time: Double) -> Recording.Cue? {
        // Short lists are cheaper to scan. Do not retain an oversized, unvalidated import.
        guard (64...100_000).contains(rows.count) else {
            if !snapshot.isEmpty { reset() }
            return rows.last { $0.time <= time }
        }
        // Both buffers are alive during this comparison. Holding the old Array value
        // guarantees copy-on-write on edits; no pointer escapes either closure.
        let unchanged = rows.count == snapshot.count && rows.withUnsafeBufferPointer { current in
            snapshot.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress }
        }
        if !unchanged {
            snapshot = rows
            ordered = rows[0].time.isFinite && rows.indices.dropFirst().allSatisfy {
                rows[$0].time.isFinite && rows[$0 - 1].time <= rows[$0].time
            }
        }
        guard ordered else { return rows.last { $0.time <= time } }
        if let last = rows.last, last.time <= time { return last }
        var low = 0, high = rows.count
        while low < high {
            let middle = low + (high - low) / 2
            if rows[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : rows[low - 1]
    }
}

private struct RecordingDocument: View {
    @ObservedObject var voice: RecordingSession
    @ObservedObject var account: CloudAccount
    @State private var documentSettings = false
    @State private var editing: Recording.Cue?
    @State private var revision = ""
    @State private var rename = false
    @State private var name = ""
    @State private var query = ""
    @State private var matches: [Recording.Cue] = []
    @State private var cueLookup = RecordingCueLookup()
    @FocusState private var searching: Bool
    @State private var follow = true
    @State private var replace = false
    @State private var exportURL: URL?
    @State private var rangeEditor = false
    @State private var replay = false
    @State private var preparingExport = false

    var body: some View {
        let note = voice.note
        let position = note == nil ? 0 : voice.displayElapsed
        NavigationStack {
            ViewThatFits(in: .vertical) {
                contents(note, at: position)
                ScrollView { contents(note, at: position).fixedSize(horizontal: false, vertical: true) }
                    .scrollDismissesKeyboard(.interactively)
            }
            .padding(.horizontal)
            .navigationTitle(voice.item?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Menu("录音操作") { actions }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { voice.expanded = false }
                }
            }
        }
        .onChange(of: voice.tab) { _, _ in cueLookup.reset(); query = ""; follow = !searching }
        .onChange(of: voice.itemID) { _, _ in cueLookup.reset() }
        .onChange(of: searching) { _, focused in
            if focused { follow = false }
        }
        .sheet(isPresented: $documentSettings) { VoiceSettings(voice: voice) }
        .sheet(isPresented: $replay) {
            if let board = voice.board, let note = voice.note { InkReplay(voice: voice, source: board.drawing, note: note) }
        }
        .sheet(isPresented: $rangeEditor) { AudioEditor(voice: voice) }
        .sheet(item: $editing) { row in revisionEditor(row) }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { clean() } })) {
            if let url = exportURL { VoiceShare(url: url) }
        }
        .confirmationDialog("重新转写会替换现有文稿及修订。", isPresented: $replace) {
            Button("重新转写", role: .destructive) { voice.transcribe() }
        }
        .alert("重命名录音", isPresented: $rename) {
            TextField("录音名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if var item = voice.item, !title.isEmpty {
                    item.title = title
                    voice.board?.change(item.id, to: item)
                }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120)
        } message: {
            Text("录音名称最多 120 个字符", tableName: "Recording")
        }
        .onDisappear { cueLookup.reset(); if !voice.expanded { clean() } }
    }

    private func contents(_ note: Recording?, at position: Double) -> some View {
        VStack(spacing: 12) {
            if let note {
                playback(note, at: position)
                document(note, at: position).frame(minHeight: 220)
            }
            if !voice.error.isEmpty { Text(voice.error).font(.footnote).foregroundStyle(.red) }
        }
    }

    private func playback(_ note: Recording, at position: Double) -> some View {
        VStack(spacing: 3) {
            AudioWave(peaks: note.peaks, fraction: position/note.duration, marks: note.marks, duration: note.duration)
                .frame(height: 38).overlay {
                    GeometryReader { proxy in
                        let width = max(1, proxy.size.width)
                        Capsule().fill(Color.accentColor).frame(width: 2).offset(x: width*position/note.duration)
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onEnded {
                            voice.seek($0.location.x / width * note.duration)
                        })
                    }
                }.accessibilityElement().accessibilityLabel(Text("播放进度", tableName: "Recording"))
                .accessibilityValue(Recording.clock(position))
                .accessibilityAdjustableAction { voice.seek(voice.elapsed + ($0 == .increment ? 5 : -5)) }
            HStack {
                Text(Recording.clock(position)); Spacer(); Text(Recording.clock(note.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 0) {
                Menu {
                    ForEach([0.5,0.75,1,1.25,1.5,2,2.5] as [Float], id: \.self) { speed in
                        Button(speed.formatted()+"×") { voice.rate = speed; voice.seek(voice.elapsed) }
                    }
                } label: {
                    Text(voice.rate.formatted()+"×").font(.subheadline).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(minWidth: 44, minHeight: 44)
                }
                Spacer(minLength: 0)
                control("gobackward.15", "快退 15 秒") { voice.seek(voice.elapsed-15) }
                control(voice.playing ? "pause.circle.fill" : "play.circle.fill", "播放或暂停", action: voice.togglePlay)
                    .font(.title).foregroundStyle(Color.accentColor)
                control("goforward.15", "快进 15 秒") { voice.seek(voice.elapsed+15) }
                Spacer(minLength: 0)
                control("bookmark.fill", "标记重点", action: voice.mark)
            }
            if !voice.busy.isEmpty || preparingExport {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(preparingExport ? String(localized: "正在导出…", table: "Recording") : voice.busy).font(.caption)
                    if !voice.busy.isEmpty { Button("取消") { voice.cancelTask() } }
                }
            }
        }
    }
    private func control(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
            .accessibilityLabel(label)
    }
    @ViewBuilder private var actions: some View {
        Button("语音转文字") { requestText() }.disabled(voice.locked)
        Button("搜索录音") {
            voice.tab = 0
            follow = false
            searching = true
        }.disabled(voice.note?.transcript.isEmpty != false)
        Button("标记重点") { voice.mark() }
        Button("查看书签") { voice.expanded = true; voice.tab = 2 }
        Button("笔记回放") { replay = true }.disabled(voice.note?.ink.isEmpty != false)
        Button(voice.note?.locked == true ? String(localized: "解锁位置", table: "Recording") : String(localized: "锁定位置")) { voice.update { $0.locked.toggle() } }
        Button(voice.followInk ? String(localized: "关闭笔记回听", table: "Recording") : String(localized: "开启笔记回听", table: "Recording")) { voice.followInk.toggle() }
        Button(voice.skipSilence ? String(localized: "保留静音", table: "Recording") : String(localized: "跳过静音", table: "Recording")) { voice.skipSilence.toggle() }
        Button("继续录音") { voice.expanded = false; voice.begin(append: true) }.disabled(voice.locked)
        Button("裁剪或分割副本") { voice.pause(); rangeEditor = true }.disabled(voice.locked)
        Button("复制到画板") {
            if var copy = voice.item {
                copy.id = UUID().uuidString
                copy.frame = copy.frame.offsetBy(dx: 20, dy: copy.frame.height + 16)
                copy.recording?.locked = false
                voice.board?.change(copy.id, to: copy)
            }
        }
        Button("重命名") { name = voice.item?.title ?? ""; rename = true }
        Button("导出音频") { export("m4a") }.disabled(preparingExport)
        if voice.note?.transcript.isEmpty == false {
            Button("导出文稿 TXT") { export("txt") }
            Button("导出 Markdown") { export("md") }
            Button("导出字幕 SRT") { export("srt") }
        }
        Button("转写设置") { documentSettings = true }
    }
    private func requestText() {
        if voice.note?.transcript.isEmpty == false { replace = true }
        else { voice.transcribe() }
    }

    private func document(_ note: Recording, at position: Double) -> some View {
        VStack(spacing: 6) {
            Picker("录音文档", selection: $voice.tab) {
                Text("转写文稿", tableName: "Recording").tag(0)
                Text("AI 总结", tableName: "Recording").tag(1)
                Text("书签").tag(2)
            }.pickerStyle(.segmented)
            if voice.tab == 2 {
                ScrollView {
                    VStack {
                        Button("在当前位置标记") { voice.mark() }.foregroundStyle(Color.accentColor)
                        ForEach(Array(note.marks.enumerated()), id: \.offset) { i, time in
                            HStack {
                                Button { voice.seek(time, start: true) } label: {
                                    Label(Recording.clock(time), systemImage: "bookmark.fill").monospacedDigit()
                                }
                                Spacer()
                                control("trash", "删除书签") { voice.update { if $0.marks.indices.contains(i) { $0.marks.remove(at: i) } } }
                            }
                        }
                    }
                }
            } else {
                let rows = voice.tab == 0 ? note.transcript : note.summary
                if rows.isEmpty {
                    Spacer()
                    if !voice.busy.isEmpty { Text(voice.caption).font(.caption).lineLimit(3) }
                    else if voice.tab == 0 { Button("在本机转写") { requestText() }.foregroundStyle(Color.accentColor) }
                    else if note.transcript.isEmpty || note.partial {
                        Button("先完成转写") { requestText() }
                    } else {
                        Button("发送文稿给 AI 助手提取重点") { voice.summarize(using: account) }
                            .buttonStyle(.borderedProminent)
                        Text("只发送文稿。中断后再次提取，可继续已保存的进度。", tableName: "Recording").font(.footnote).foregroundStyle(.secondary)
                        Button("仅在本机摘录") { voice.summarize(using: account, local: true) }
                            .buttonStyle(.bordered)
                    }
                    Spacer()
                } else {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索录音", text: $query).font(.subheadline)
                            .focused($searching).submitLabel(.search)
                            .autocorrectionDisabled().frame(minHeight: 44)
                        if !query.isEmpty { control("xmark.circle", "清除搜索") { query = "" } }
                        Button {
                            if !follow {
                                searching = false
                                query = ""
                            }
                            follow.toggle()
                        } label: {
                            Text(follow ? String(localized: "跟随中", table: "Recording") : String(localized: "跟随播放", table: "Recording")).font(.caption.weight(.medium))
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .foregroundStyle(Color.accentColor)
                        .accessibilityAddTraits(follow ? .isSelected : [])
                    }
                    if voice.tab == 0 && note.partial { Button("有新片段，重新转写全部") { requestText() }.font(.caption) }
                    if voice.tab == 1 {
                        if !note.generated { Text("重点摘录", tableName: "Recording").font(.caption).foregroundStyle(.secondary) }
                        Menu("提取重点", systemImage: "text.badge.star") {
                            Button("发送文稿给 AI 助手提取重点") { voice.summarize(using: account) }
                            Button("重新发送文稿给 AI 助手提取重点") { voice.summarize(using: account, refresh: true) }
                            Button("仅在本机摘录") { voice.summarize(using: account, local: true) }
                        }.disabled(voice.locked)
                    }
                    transcript(rows, at: position)
                }
            }
        }
    }

    private func transcript(_ rows: [Recording.Cue], at position: Double) -> some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = term.isEmpty ? rows : matches
        let active = cueLookup.row(in: rows, at: position)?.id
        let target = follow && term.isEmpty ? active : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if visible.isEmpty {
                        Text("没有匹配的录音文字", tableName: "Recording").font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                    }
                    ForEach(visible) { row in
                        HStack(alignment: .top, spacing: 6) {
                            Button { voice.seek(row.time, start: true) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(Recording.clock(row.time)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(row.display).font(.subheadline).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            control("pencil.and.scribble", "定位对应笔迹") { voice.reveal(row.time) }
                        }
                        .padding(7).background(Color.accentColor.opacity(active == row.id ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10))
                        .id(row.id)
                        .contextMenu {
                            Button("编辑文字") { revision = row.display; editing = row }
                            Button("复制") { UIPasteboard.general.string = row.display }
                            Button("添加到画板") {
                                guard let board = voice.board else { return }
                                var text = BoardBlock(kind: .text, title: Recording.clock(row.time), text: row.display)
                                text.center(at: board.boardCenter)
                                board.apply(text, centerNew: false)
                                voice.expanded = false
                            }
                            if row.edited != nil { Button("恢复原文") { revise(row, to: nil) } }
                        }
                    }
                }
            }
            .frame(minHeight: 120)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in
                if follow { follow = false }
            })
            .onChange(of: target, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
            // Keep substring matching off the 90 ms playback clock.
            .onChange(of: term, initial: true) { updateMatches(rows, term) }
            .onChange(of: rows) { updateMatches(rows, term) }
            .onChange(of: voice.itemID) { _, _ in query = ""; matches = []; follow = true }
        }
    }

    private func updateMatches(_ rows: [Recording.Cue], _ term: String) {
        matches = term.isEmpty ? [] : rows.filter { $0.display.localizedStandardContains(term) }
    }

    private func revise(_ row: Recording.Cue, to value: String?) {
        voice.update { data in
            if let i = data.transcript.firstIndex(where: { $0.id == row.id }) {
                data.transcript[i].edited = value; data.summary = []
            }
            if let i = data.summary.firstIndex(where: { $0.id == row.id }) { data.summary[i].edited = value }
        }
    }
    private func revisionEditor(_ row: Recording.Cue) -> some View {
        NavigationStack {
            TextEditor(text: $revision).studyWritingTools().padding().navigationTitle(Recording.clock(row.time))
                .toolbar {
                    Button("取消") { editing = nil }
                    Button("保存") { revise(row, to: revision); editing = nil }.disabled(revision.isEmpty || voice.locked)
                }
        }.presentationDetents([.medium, .large])
    }

    private func clean() {
        if let exportURL { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
        exportURL = nil
    }

    private func export(_ ext: String) {
        guard let data = voice.note, !preparingExport else { return }
        preparingExport = true
        Task {
            defer { preparingExport = false }
            do { exportURL = try await VoiceFiles.export(data, ext: ext) }
            catch { voice.error = error.localizedDescription }
        }
    }
}

struct VoiceShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// The visible form and VoiceOver actions share native buttons and the same
/// per-take guard. No global shortcuts intercept typing or Pencil input.
@MainActor
struct LiveRecordingCommands: View {
    @ObservedObject var voice: RecordingSession
    let take: String
    let paused: Bool

    var body: some View {
        if paused {
            Button("继续录音", systemImage: "play.fill") { voice.perform(.resume, for: take) }
                .accessibilityIdentifier("capture-resume")
        } else {
            Button("暂停录音", systemImage: "pause.fill") { voice.perform(.pause, for: take) }
                .accessibilityIdentifier("capture-pause")
            let enabled = voice.permitsBackgroundCapture
            Button {
                voice.setBackgroundCapture(!enabled, for: take)
            } label: {
                Label {
                    if enabled { Text("关闭本次后台录音", tableName: "Recording") }
                    else { Text("锁屏或切换应用时继续本次录音", tableName: "Recording") }
                } icon: { Image(systemName: enabled ? "lock.open" : "lock") }
            }
            .accessibilityIdentifier("capture-background")
        }
        Button("标记重点", systemImage: "bookmark") { voice.perform(.mark, for: take) }
            .accessibilityIdentifier("capture-mark")
    }
}

struct RecordButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var voice: RecordingSession
    let step: CGFloat
    let horizontal: Bool
    let closePopups: () -> Void

    var body: some View {
        let take = voice.activeTakeForControls
        let paused = voice.paused
        Button {
            closePopups()
            if let take { voice.perform(.finish, for: take) }
            else if !voice.capturing && !voice.preparing { voice.begin() }
        } label: {
            Group {
                if voice.capturing {
                    Image(systemName: "stop.circle.fill").font(.system(size: 24, weight: .medium)).foregroundStyle(.red)
                        .overlay(alignment: .bottomTrailing) {
                            if voice.permitsBackgroundCapture {
                                Image(systemName: "lock.fill").font(.caption2.bold())
                                    .padding(2).background(.regularMaterial, in: Circle())
                                    .offset(x: 5, y: 5).accessibilityHidden(true)
                            }
                        }
                } else if voice.preparing {
                    if reduceMotion {
                        Image(systemName: "hourglass")
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } else { ToolbarGlyph(name: "mic") }
            }.frame(width: horizontal ? step : 48, height: horizontal ? 48 : step).contentShape(Rectangle())
        }
        .disabled(voice.preparing || !voice.busy.isEmpty)
        .accessibilityIdentifier("record-audio")
        .accessibilityLabel(buttonLabel)
        .accessibilityValue(take == nil ? Text(verbatim: "") :
                            (paused ? Text("已暂停") : voice.permitsBackgroundCapture
                                ? Text("正在录音，本次已开启后台录音", tableName: "Recording") : Text("正在录音")))
        .accessibilityActions {
            if let take { LiveRecordingCommands(voice: voice, take: take, paused: paused) }
        }
        .contextMenu {
            if let take {
                Button("定位录音卡片") {
                    guard voice.activeTakeForControls == take else { return }
                    voice.locateRecording()
                }
                LiveRecordingCommands(voice: voice, take: take, paused: paused)
            }
            Button("录音设置") { voice.settings = true }
        }
    }
    private var buttonLabel: Text {
        if voice.capturing { return Text("结束录音", tableName: "Recording") }
        if voice.preparing { return Text("正在准备录音", tableName: "Recording") }
        return Text("开始录音", tableName: "Recording")
    }
}

/// Read-only replay. Playback never mutates the canvas, history or saved ink.
private struct InkReplay: View {
    @ObservedObject var voice: RecordingSession
    @Environment(\.dismiss) private var dismiss
    let source: PKDrawing
    let note: Recording
    @State private var strokes: [(Double, PKStroke)] = []
    @State private var preview: UIImage?
    @State private var end = -1
    @State private var cueLookup = RecordingCueLookup()

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(Text("同步手写笔迹", tableName: "Recording"))
                } else {
                    ContentUnavailableView("当前时段暂无笔迹", systemImage: "pencil.line")
                }
                if let row = cueLookup.row(in: voice.note?.transcript ?? [], at: voice.displayElapsed) {
                    Text(row.display).font(.body).lineLimit(4)
                }
                Slider(value: Binding(get: { voice.displayElapsed }, set: { voice.seek($0) }), in: 0...note.duration)
                    .accessibilityLabel(Text("播放进度", tableName: "Recording")).accessibilityValue(Recording.clock(voice.displayElapsed))
                HStack(spacing: 12) {
                    Text(Recording.clock(voice.displayElapsed)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Button { voice.seek(voice.elapsed - 15) } label: { Image(systemName: "gobackward.15").frame(width: 44, height: 44) }
                        .accessibilityLabel("快退 15 秒")
                    Button(action: voice.togglePlay) { Image(systemName: voice.playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44) }
                        .accessibilityLabel("播放或暂停")
                    Button { voice.seek(voice.elapsed + 15) } label: { Image(systemName: "goforward.15").frame(width: 44, height: 44) }
                        .accessibilityLabel("快进 15 秒")
                }.font(.title3)
            }.padding().navigationTitle("笔记回放").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .onAppear {
            strokes = source.strokes.compactMap { stroke in note.ink[stroke.groupKey].map { ($0, stroke) } }
                .sorted { $0.0 < $1.0 }
            render()
        }
        .onChange(of: voice.displayElapsed) { _, _ in render() }
        .onDisappear { cueLookup.reset() }
    }
    private func render() {
        var lo = 0, hi = strokes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if strokes[mid].0 <= voice.elapsed { lo = mid + 1 } else { hi = mid }
        }
        guard lo != end else { return }
        end = lo
        guard lo > 0 else { preview = nil; return }
        let last = strokes[lo-1].1.renderBounds
        let area = CGRect(x: last.midX-390, y: last.midY-260, width: 780, height: 520)
        let group = strokes[..<lo].suffix(700).map { $0.1 }.filter { $0.renderBounds.intersects(area) }
        preview = PKDrawing(strokes: group).image(from: area, scale: 1.5)
    }
}

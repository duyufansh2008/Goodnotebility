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

/// Lightweight board thumbnail. Transport controls map to the unrotated world frame.
struct RecordingBlock: View {
    let item: BoardBlock
    let note: Recording
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 7) {
                HStack {
                    Image(systemName: "waveform.circle.fill").foregroundStyle(Color.accentColor)
                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Image(systemName: "ellipsis").frame(width: 28)
                }
                AudioWave(peaks: note.peaks, marks: note.marks, duration: note.duration).frame(height: 38)
                HStack(spacing: 32) {
                    Image(systemName: "gobackward.15")
                    Image(systemName: "play.fill")
                    Image(systemName: "goforward.15")
                }.font(.title3)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) { Text(Recording.clock(note.duration)).font(.caption.monospacedDigit()) }
                .overlay(alignment: .trailing) { Image(systemName: note.transcript.isEmpty ? "chevron.down" : "text.alignleft") }
            }
            .padding(.horizontal, 14).frame(width: 340, height: 126)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(.secondary.opacity(0.28)))
            .scaleEffect(x: geo.size.width / 340, y: geo.size.height / 126, anchor: .topLeading)
        }.accessibilityElement(children: .ignore).accessibilityLabel(item.title + " " + Recording.clock(note.duration))
    }
}

struct RecordingPanel: View {
    @ObservedObject var voice: RecordingSession
    @State private var offset = CGSize.zero
    @GestureState private var delta = CGSize.zero
    @State private var editing: Recording.Cue?
    @State private var revision = ""
    @State private var rename = false
    @State private var name = ""
    @State private var query = ""
    @State private var follow = true
    @State private var replace = false
    @State private var exportURL: URL?
    @State private var rangeEditor = false
    @State private var replay = false
    @State private var preparingExport = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            if voice.active {
                let w = min(438, max(220, geo.size.width-68))
                let mini = voice.minimized
                let width = mini ? min(w, 238) : w
                let slide = min(geo.size.width - width - 10, max(10, 16+offset.width+delta.width))
                let top = geo.safeAreaInsets.top + 62
                let room = max(0, geo.size.height-top-geo.safeAreaInsets.bottom-24)
                let listHeight = min(340, max(94, room - 275))
                let height: CGFloat = mini ? 56.0 : voice.capturing ? 145.0 : (voice.expanded ? listHeight+257 : 170)
                VStack(spacing: 8) {
                    if mini { compact }
                    else {
                        header
                        if voice.capturing { capture }
                        else if let data = voice.note {
                            playback(data)
                            if voice.expanded { document(data).frame(height: listHeight) }
                        }
                    }
                }
                .padding(.vertical, mini ? 6 : 10).padding(.horizontal, 12)
                .frame(width: width)
                .deskGlass(radius: 21)
                .overlay(RoundedRectangle(cornerRadius: 21).stroke(.secondary.opacity(0.2)))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .buttonStyle(.plain)
                .offset(x: slide, y: min(max(geo.safeAreaInsets.top+4, geo.size.height-height-12), max(6, top+offset.height+delta.height)))
                .animation(reduced ? nil : .snappy(duration: 0.24), value: voice.expanded)
                .animation(reduced ? nil : .snappy(duration: 0.21), value: voice.minimized)
                .transition(.opacity)
                .onChange(of: voice.itemID) { _, _ in query = ""; follow = true; offset = .zero }
            }
        }
        .sheet(isPresented: $voice.settings) { VoiceSettings(voice: voice) }
        .sheet(isPresented: $replay) {
            if let board = voice.board, let note = voice.note { InkReplay(voice: voice, source: board.drawing, note: note) }
        }
        .sheet(isPresented: $rangeEditor) { AudioEditor(voice: voice) }
        .sheet(item: $editing) { row in revisionEditor(row) }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { clean() } })) {
            if let url = exportURL { VoiceShare(url: url) }
        }
        .confirmationDialog("录音操作", isPresented: $voice.more, titleVisibility: .hidden) { actions }
        .confirmationDialog("重新转写会替换现有文稿及修订。", isPresented: $replace) {
            Button("重新转写", role: .destructive) { voice.transcribe() }
        }
        .alert("重命名录音", isPresented: $rename) {
            TextField("录音名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if var item = voice.item, !name.isEmpty {
                    item.title = String(name.prefix(120)); voice.board?.change(item.id, to: item)
                }
            }
        }
        .alert("录音笔记", isPresented: Binding(get: { !voice.error.isEmpty && !voice.settings }, set: { if !$0 { voice.error = "" } })) {
            Button("好", role: .cancel) {}
            Button("转写设置") { voice.settings = true }
        } message: { Text(voice.error) }
        .onDisappear { clean() }
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: 5).updating($delta) { value, state, _ in state = value.translation }
            .onEnded { value in
                offset.width = min(1024, max(-10, offset.width+value.translation.width))
                offset.height = min(1024, max(-64, offset.height+value.translation.height))
            }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: voice.capturing ? "record.circle.fill" : "waveform")
                .foregroundStyle(voice.capturing ? Color.red : Color.accentColor)
            Text(voice.capturing ? (voice.paused ? "已暂停" : "正在录音") : voice.item?.title ?? "")
                .font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle()).gesture(move)
            control("minus", "最小化") { voice.minimized = true }
            if !voice.capturing {
                Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 34, height: 32) }
                    .accessibilityLabel("录音操作")
                control("xmark", "关闭") { voice.close() }
            }
        }
    }
    private var compact: some View {
        HStack(spacing: 8) {
            if voice.capturing { Circle().fill(.red).frame(width: 9, height: 9) }
            else { control(voice.playing ? "pause.fill" : "play.fill", "播放或暂停", action: voice.togglePlay) }
            Text(Recording.clock(voice.elapsed)).monospacedDigit().frame(maxWidth: .infinity).gesture(move)
            if voice.capturing { control("stop.fill", "结束录音", action: voice.finish).foregroundStyle(.red) }
            control("arrow.up.left.and.arrow.down.right", "展开录音") { voice.minimized = false; offset = .zero }
        }
    }
    private var capture: some View {
        VStack(spacing: 5) {
            AudioWave(peaks: voice.peaks, live: true).frame(height: 30).accessibilityHidden(true)
            if !voice.caption.isEmpty { Text(voice.caption).font(.caption).lineLimit(2) }
            if !voice.marks.isEmpty { Text("已标记 " + String(voice.marks.count) + " 处").font(.caption2).foregroundStyle(.secondary) }
            HStack(spacing: 12) {
                Text(Recording.clock(voice.elapsed)).font(.headline.monospacedDigit())
                Spacer()
                control("bookmark.fill", "标记重点", action: voice.mark)
                    .accessibilityValue(String(voice.marks.count))
                control(voice.paused ? "play.fill" : "pause.fill", "暂停或继续", action: voice.togglePause)
                control("stop.circle.fill", "结束录音", action: voice.finish).foregroundStyle(.red).font(.title2)
            }
        }
    }
    private func playback(_ note: Recording) -> some View {
        VStack(spacing: 3) {
            AudioWave(peaks: note.peaks, fraction: voice.elapsed/note.duration, marks: note.marks, duration: note.duration)
                .frame(height: 38).overlay {
                    GeometryReader { proxy in
                        let width = max(1, proxy.size.width)
                        Capsule().fill(Color.accentColor).frame(width: 2).offset(x: width*voice.elapsed/note.duration)
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onEnded {
                            voice.seek($0.location.x / width * note.duration)
                        })
                    }
                }.accessibilityElement().accessibilityLabel("播放进度")
                .accessibilityValue(Recording.clock(voice.elapsed))
                .accessibilityAdjustableAction { voice.seek(voice.elapsed + ($0 == .increment ? 5 : -5)) }
            HStack {
                Text(Recording.clock(voice.elapsed)); Spacer(); Text(Recording.clock(note.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 2) {
                Menu {
                    ForEach([0.5,0.75,1,1.25,1.5,2,2.5] as [Float], id: \.self) { speed in
                        Button(speed.formatted()+"×") { voice.rate = speed; voice.seek(voice.elapsed) }
                    }
                } label: { Text(voice.rate.formatted()+"×").font(.subheadline).frame(minWidth: 40, minHeight: 36) }
                Spacer()
                control("gobackward.15", "快退 15 秒") { voice.seek(voice.elapsed-15) }
                control(voice.playing ? "pause.circle.fill" : "play.circle.fill", "播放或暂停", action: voice.togglePlay)
                    .font(.title).foregroundStyle(Color.accentColor)
                control("goforward.15", "快进 15 秒") { voice.seek(voice.elapsed+15) }
                Spacer()
                control(voice.expanded ? "chevron.up" : "chevron.down", "展开或收起文稿") { voice.expanded.toggle() }
            }
            if !voice.busy.isEmpty || preparingExport {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(preparingExport ? "正在导出…" : voice.busy).font(.caption)
                    if !voice.busy.isEmpty { Button("取消") { voice.cancelTask() } }
                }
            }
        }
    }
    private func control(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(minWidth: 36, minHeight: 35).contentShape(Rectangle()) }
            .accessibilityLabel(label)
    }
    @ViewBuilder private var actions: some View {
        Button("总结录音") { voice.summarize() }.disabled(voice.locked)
        Button("语音转文字") { requestText() }.disabled(voice.locked)
        Button("搜索录音") { voice.expanded = true; voice.tab = 0; follow = false }
        Button("标记重点") { voice.mark() }
        Button("查看书签") { voice.expanded = true; voice.tab = 2 }
        Button("笔记回放") { replay = true }.disabled(voice.note?.ink.isEmpty != false)
        Button(voice.note?.locked == true ? "解锁位置" : "锁定位置") { voice.update { $0.locked.toggle() } }
        Button(voice.followInk ? "关闭笔记回听" : "开启笔记回听") { voice.followInk.toggle() }
        Button(voice.skipSilence ? "保留静音" : "跳过静音") { voice.skipSilence.toggle() }
        Button("继续录音") { voice.begin(append: true) }.disabled(voice.locked)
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
        Button("转写设置") { voice.settings = true }
    }
    private func requestText() {
        if voice.note?.transcript.isEmpty == false { replace = true }
        else { voice.transcribe() }
    }

    private func document(_ note: Recording) -> some View {
        VStack(spacing: 6) {
            Picker("录音文档", selection: $voice.tab) {
                Text("转写文稿").tag(0)
                Text(note.generated ? "AI 总结" : "重点摘录").tag(1)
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
                    else { Button("总结录音") { voice.summarize() }.foregroundStyle(Color.accentColor) }
                    Spacer()
                } else {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索录音", text: $query).font(.subheadline)
                        if !query.isEmpty { control("xmark.circle", "清除搜索") { query = "" } }
                        Button(follow ? "跟随中" : "跟随播放") { follow.toggle() }.font(.caption).foregroundStyle(Color.accentColor)
                    }
                    if voice.tab == 0 && note.partial { Button("有新片段，重新转写全部") { requestText() }.font(.caption) }
                    if voice.tab == 1 && !note.generated { Text("设备端 AI 不可用，以下为原文摘录").font(.caption2).foregroundStyle(.secondary) }
                    transcript(rows)
                }
            }
        }
    }

    private func transcript(_ rows: [Recording.Cue]) -> some View {
        let active = rows.last { $0.time <= voice.elapsed }?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(rows.filter { query.isEmpty || $0.display.localizedStandardContains(query) }) { row in
                        HStack(alignment: .top, spacing: 6) {
                            Button { voice.seek(row.time, start: true) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(Recording.clock(row.time)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(row.display).font(.subheadline).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, alignment: .leading)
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
                                voice.minimized = true
                            }
                            if row.edited != nil { Button("恢复原文") { revise(row, to: nil) } }
                        }
                    }
                }
            }.simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in follow = false })
            .onChange(of: active, initial: true) { _, id in
                if follow, query.isEmpty, let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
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
            TextEditor(text: $revision).padding().navigationTitle(Recording.clock(row.time))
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

struct RecordButton: View {
    @ObservedObject var voice: RecordingSession
    var body: some View {
        Button {
            if voice.capturing { voice.minimized = false }
            else { voice.begin() }
        } label: {
            Image(systemName: voice.capturing ? "record.circle.fill" : "mic.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(voice.capturing ? Color.red : Color.primary)
                .frame(width: 44, height: 44).contentShape(Circle()).deskMaterial()
        }
        .disabled(voice.preparing || !voice.busy.isEmpty)
        .accessibilityIdentifier("record-audio").accessibilityLabel(voice.capturing ? "显示录音" : "开始录音")
        .contextMenu { Button("录音设置") { voice.settings = true } }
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("同步手写笔迹")
                } else {
                    ContentUnavailableView("当前时段暂无笔迹", systemImage: "pencil.line")
                }
                if let row = voice.currentRow { Text(row.display).font(.body).lineLimit(4) }
                Slider(value: Binding(get: { voice.elapsed }, set: { voice.seek($0) }), in: 0...note.duration)
                HStack(spacing: 24) {
                    Text(Recording.clock(voice.elapsed)).monospacedDigit()
                    Button { voice.seek(voice.elapsed - 15) } label: { Image(systemName: "gobackward.15") }
                    Button(action: voice.togglePlay) { Image(systemName: voice.playing ? "pause.fill" : "play.fill") }
                    Button { voice.seek(voice.elapsed + 15) } label: { Image(systemName: "goforward.15") }
                }.font(.title3)
            }.padding().navigationTitle("笔记回放").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .onAppear {
            strokes = source.strokes.compactMap { stroke in note.ink[stroke.groupKey].map { ($0, stroke) } }
                .sorted { $0.0 < $1.0 }
            render()
        }
        .onChange(of: voice.elapsed) { _, _ in render() }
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

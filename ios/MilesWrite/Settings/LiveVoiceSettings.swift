import SwiftUI
import AVFoundation

extension LiveNarration {
    var title: String {
        switch self {
        case .automatic: String(localized:"自动选择",table:"Assistant")
        case .yue: String(localized:"粤语",table:"Assistant")
        case .en: "English"
        case .zh: String(localized:"普通话",table:"Assistant")
        }
    }
}

struct LiveNarrationPicker: View {
    @AppStorage(LiveNarration.key) private var language = LiveNarration.automatic
    var body: some View {
        Picker(selection:$language) {
            ForEach(LiveNarration.allCases,id:\.self) { option in
                Text(verbatim:option.title).tag(option)
            }
        } label: { Text("讲解语言",tableName:"Assistant") }
        .accessibilityIdentifier("live-voice-language")
    }
}

struct LiveListeningPicker: View {
    @AppStorage(LiveNarration.inputKey) private var input = LiveNarration.automatic
    var body: some View {
        Picker(selection:$input) {
            Text("跟随讲解语言",tableName:"Assistant").tag(LiveNarration.automatic)
            ForEach([LiveNarration.yue,.zh,.en],id:\.self) { value in
                Text(verbatim:value.title).tag(value)
            }
        } label: { Text("Live 听写语言",tableName:"Assistant") }
    }
}

/// One installation continues across settings navigation and windows.
@MainActor
private final class LiveVoiceLibrary: ObservableObject {
    static let shared = LiveVoiceLibrary()
    let sample = TutorSpeech()
    @Published var example: LiveNarration?
    private(set) var comparing = false
    @Published var previewError: LiveVoicePack?
    var owner: UUID?

    func preview(_ language: LiveNarration,text: String,window: UUID,style: LiveVoicePreview,comparing:Bool) {
        self.comparing = comparing
        owner = window
        example = language
        previewError = nil
        sample.read(text,id:UUID(),live:language,preview:style) { [weak self] in self?.previewError = language.pack }
    }
    func leave(_ window: UUID) {
        guard window == owner else { return }
        sample.stop()
        owner = nil
    }

    @Published var active: LiveVoicePack?
    @Published var transfer: SearchTransfer?
    @Published var failed: LiveVoicePack?
    @Published var installed = Set(LiveVoicePack.allCases.filter(\.installed))
    private var job: Task<Void,Never>?

    func start(_ pack: LiveVoicePack, removing: Bool = false) {
        guard job == nil else { return }
        if removing { sample.stop(); previewError = nil }
        active = pack
        failed = nil
        transfer = removing ? nil : SearchTransfer(phase:.downloading,total:pack.remaining)
        job = Task {
            defer {
                installed = Set(LiveVoicePack.allCases.filter(\.installed))
                transfer = nil
                active = nil
                job = nil
            }
            do {
                if removing { try await LiveVoiceEngine.shared.remove(pack) }
                else {
                    try await pack.install { [weak self] change in
                        Task { @MainActor [weak self] in
                            guard let self, self.active == pack, let old = self.transfer,
                                  change.sampledAt >= old.sampledAt else { return }
                            self.transfer = change
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { failed = pack }
            }
        }
    }

    func cancel() { job?.cancel() }
}

/// Two controls in the settings card can preview Mandarin; one follows the
/// chosen voice and the other follows the comparison picker. Describe and
/// identify the same role that actually owns the sample.
struct LiveVoicePreviewControl {
    let language: LiveNarration
    let sampleStyle: LiveVoicePreview?

    var comparing: Bool { sampleStyle == nil }
    var identifier: String {
        comparing ? "live-voice-compare-" + language.rawValue : "live-voice-selected-preview"
    }

    func matchesPlayback(active: Bool, example: LiveNarration?, comparing: Bool) -> Bool {
        active && example == language && self.comparing == comparing
    }

    func playbackStyle(comparisonStyle: LiveVoicePreview) -> LiveVoicePreview {
        sampleStyle ?? comparisonStyle
    }

    func title(playing: Bool) -> String {
        if comparing {
            return playing
                ? String(localized: "停止读法试听 · \(language.title)", table: "Settings")
                : String(localized: "试听读法 · \(language.title)", table: "Settings")
        }
        return playing
            ? String(localized: "停止音色试听", table: "Settings")
            : String(localized: "试听所选音色", table: "Settings")
    }
}

struct LiveVoiceSettings: View {
    @ObservedObject private var scheduler = LocalWorkScheduler.shared
    @ObservedObject private var library = LiveVoiceLibrary.shared
    @ObservedObject private var sample = LiveVoiceLibrary.shared.sample
    @State private var window = UUID()
    @Environment(\.scenePhase) private var phase
    @State private var removal: LiveVoicePack?
    @State private var style = LiveVoicePreview.lesson
    @AppStorage(LiveNarration.mandarinKey) private var mandarin = ""
    @State private var voices = [AVSpeechSynthesisVoice]()

    private func loadVoices() {
        voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "zh-CN" }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    private func voiceLabel(_ voice:AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return voice.name + " · " + String(localized:"高品质",table:"Assistant")
        case .enhanced: return voice.name + " · " + String(localized:"增强",table:"Assistant")
        default: return voice.name
        }
    }

    private var mandarinPicker: some View {
        VStack(alignment:.leading,spacing:4) {
            Picker(selection:$mandarin) {
                Text("优先使用下载的语音包",tableName:"Assistant").tag("")
                Text("系统声音",tableName:"Assistant").tag("system")
                ForEach(voices,id:\.identifier) { voice in
                    Text(verbatim:voiceLabel(voice)).tag(voice.identifier)
                }
                if !mandarin.isEmpty && mandarin != "system" && !voices.contains(where:{ $0.identifier == mandarin }) {
                    Text("所选音色不可用，改用系统声音",tableName:"Assistant").tag(mandarin)
                }
            } label: { Text("普通话音色",tableName:"Assistant") }
                .pickerStyle(.menu).frame(minHeight:44)
                .accessibilityIdentifier("live-mandarin-voice")
                .onChange(of:mandarin) { _,_ in library.leave(window) }
            Text("可在系统辅助功能中下载更多普通话音色。选好后点试听，下一次讲解就会使用。",tableName:"Assistant")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            preview(.zh,"先看这两行。你发现了吗？这里要用平均存货，所以，先把年初和年末的数加起来，再除以二。",
                    sampleStyle:mandarin.isEmpty && library.installed.contains(.base) ? .lesson : .system)
                .disabled(scheduler.speechCount > 0)
        }.onAppear { loadVoices() }
            .onChange(of:phase) { _,state in if state == .active { loadVoices() } }
    }

    var body: some View {
        SettingsCard {
            Text("Live 讲解语音",tableName:"Assistant").font(.headline).accessibilityAddTraits(.isHeader)
            LiveNarrationPicker().pickerStyle(.menu).frame(minHeight:44)
            mandarinPicker
            LiveListeningPicker().pickerStyle(.menu).frame(minHeight:44)
            Text("按需从 GitHub 下载，合成语音在本机完成。未下载时使用系统声音。",tableName:"Assistant")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !library.installed.isEmpty {
                Picker(selection:$style) {
                    Text("讲解读法",tableName:"Assistant").tag(LiveVoicePreview.lesson)
                    Text("原文直读",tableName:"Assistant").tag(LiveVoicePreview.original)
                    Text("系统声音",tableName:"Assistant").tag(LiveVoicePreview.system)
                } label: { Text("对比试听",tableName:"Assistant") }
                    .pickerStyle(.menu).frame(minHeight:44)
                    .onChange(of:style) { _,_ in library.leave(window) }
            }
            ForEach(LiveVoicePack.allCases,id:\.self) { pack in
                Divider()
                row(pack)
            }
        }.onDisappear { library.leave(window) }
            .onChange(of:scheduler.speechCount) { _,count in if count > 0 { library.leave(window) } }
            .onChange(of:phase) { _,state in if state != .active { library.leave(window) } }
            .confirmationDialog(String(localized:"移除本机语音文件？",table:"Assistant"),
                                isPresented:Binding(get:{ removal != nil },set:{ if !$0 { removal = nil } }),
                                titleVisibility:.visible,presenting:removal) { pack in
                Button(String(localized:"移除",table:"Assistant"),role:.destructive) {
                    library.start(pack,removing:true)
                }
            }
    }

    @ViewBuilder private func row(_ pack: LiveVoicePack) -> some View {
        let title = pack == .yue ? LiveNarration.yue.title : String(localized:"普通话与英语",table:"Assistant")
        let ready = library.installed.contains(pack)
        let busy = library.active == pack
        let incomplete = !ready && pack.incomplete
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:4) {
                Text(verbatim:title).font(.body.weight(.medium))
                if ready {
                    Label { Text("已下载",tableName:"Assistant") } icon: { Image(systemName:"checkmark.circle.fill") }
                        .font(.footnote).foregroundStyle(.secondary)
                } else if !busy {
                    Text(verbatim:SearchTransfer.size(Double(pack.remaining))).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if busy {
                if library.transfer != nil {
                    Button(String(localized:"取消",table:"Assistant")) { library.cancel() }.frame(minHeight:44)
                } else { ProgressView() }
            } else {
                if ready || incomplete {
                    Button(role:.destructive) { removal = pack } label: {
                        Image(systemName:"trash").frame(width:44,height:44)
                    }.accessibilityLabel(String(localized:"移除",table:"Assistant") + title)
                        .disabled(library.active != nil)
                }
                if !ready {
                    Button(incomplete ? String(localized:"继续下载",table:"Assistant") : String(localized:"下载",table:"Assistant")) {
                        library.start(pack)
                    }.buttonStyle(.bordered).frame(minHeight:44).disabled(library.active != nil)
                        .accessibilityLabel(String(localized:"下载",table:"Assistant") + title)
                        .accessibilityIdentifier("live-voice-download-" + pack.rawValue)
                }
            }
        }
        if busy, let transfer = library.transfer {
            ProgressView(value:transfer.fraction)
            TimelineView(.periodic(from:.now,by:1)) { _ in
                if transfer.phase == .verifying {
                    Text("正在校验语音文件",tableName:"Assistant")
                } else {
                    let rate = transfer.speed(at:ProcessInfo.processInfo.systemUptime)
                    let received = SearchTransfer.size(Double(transfer.received))
                    let total = SearchTransfer.size(Double(transfer.total))
                    let left = SearchTransfer.size(Double(max(0,transfer.total-transfer.received)))
                    Text(verbatim:"\(received) / \(total) · \(Int(transfer.fraction*100))% · \(SearchTransfer.size(rate))/s")
                    Text(String(localized:"剩余 \(left)",table:"Assistant"))
                        .monospacedDigit()
                }
            }.font(.footnote).foregroundStyle(.secondary)
        }
        if library.failed == pack {
            Text("未能完成操作。请检查网络和可用空间后重试。",tableName:"Assistant")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if library.previewError == pack {
            Text("无法播放已下载的声音。请稍后重试或重新下载。",tableName:"Assistant")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if ready && !busy {
            Group {
                if pack == .yue {
                    preview(.yue,"睇吓 2020年 P1 嘅 5(B)。Returns inwards 寫住 (4,000)，點解 Net sales 係 786,000 呢？")
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack { baseComparisonButtons }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading) { baseComparisonButtons }
                    }
                }
            }.disabled(scheduler.speechCount > 0)
        }
    }

    @ViewBuilder private var baseComparisonButtons: some View {
        preview(.zh,"看一下 2020年 P1 的 5(B)。销售退回是 (4,000)，为什么销售净额是 786,000？")
        preview(.en,"Look at 2020 P1, 5(B). Returns inwards are (4,000). Why are net sales 786,000?")
    }

    private func preview(_ language: LiveNarration,_ text: String,sampleStyle:LiveVoicePreview? = nil) -> some View {
        let control = LiveVoicePreviewControl(language: language, sampleStyle: sampleStyle)
        let playing = control.matchesPlayback(active: sample.current != nil, example: library.example, comparing: library.comparing)
        return Button {
            if playing { sample.stop() }
            else {
                library.preview(language,text:text,window:window,style:control.playbackStyle(comparisonStyle: style),comparing:control.comparing)
            }
        } label: {
            Label(control.title(playing: playing),systemImage:playing ? "stop.fill" : "play.fill")
                .font(.subheadline).frame(minHeight:44)
        }
        .accessibilityIdentifier(control.identifier)
    }
}

import SwiftUI

struct InkPreferences: View {
    let book: Notebook
    let paused: Bool
    @AppStorage private var language: String
    @AppStorage("inkEngine") private var mode = "pencil"
    @AppStorage("inkInterval") private var interval = 30
    @AppStorage("studyBackgroundIndex") private var backgroundIndex = false
    @AppStorage("imageOCR") private var images = false
    @AppStorage("ocrCoreML") private var coreML = true
    @AppStorage("inkPackRevision") private var revision = ""
    @ObservedObject private var pack = InkPack.shared
    @ObservedObject private var documents = DocumentOCR.shared
    @State private var confirm = false
    @State private var issue: String?

    init(book: Notebook, paused: Bool) {
        self.book = book
        self.paused = paused
        _language = AppStorage(wrappedValue: "zh-Hans", InkOptions.languageKey(book))
    }

    var body: some View {
        SettingsCard("手写识别") {
            Text(book.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Picker("当前画板语言", selection: $language) {
                Text("简体中文优先").tag("zh-Hans")
                Text("繁体中文优先").tag("zh-Hant")
                Text("中英混写").tag("mixed")
                Text("跟随系统").tag("auto")
            }.onChange(of: language) { _, _ in documents.retry += 1 }
            Divider()
            Picker("识别方式", selection: $mode) {
                if #available(iOS 27.0, *) { Text("仅 PencilKit").tag("pencil") }
                else { Text("Apple Vision").tag("pencil") }
                if #available(iOS 27.0, *) { Text("Vision 复核").tag("vision") }
                #if canImport(MLKitDigitalInkRecognition)
                Text("Google ML Kit Digital Ink").tag("google")
                #endif
                Text("PaddleOCR Small · 21 MB").tag("small")
                Text("PaddleOCR Medium · 77 MB").tag("medium")
            }
            #if canImport(MLKitDigitalInkRecognition)
            if mode == "google" { google }
            #endif
            if mode == "small" || mode == "medium" {
                Text("选择后下载识别器。手动转写和疑似漏字时在本机复核。").font(.footnote).foregroundStyle(.secondary)
                if !InkOptions.enabled && !images {
                    if let transfer = documents.transfer { SearchTransferView(transfer: transfer) }
                    if let error = documents.error { Button(error) { documents.retry += 1 } }
                }
            }
            if mode == "small" || mode == "medium" || images {
                Toggle("优先使用 Core ML", isOn: $coreML)
                Text("神经网络引擎由系统调度，长行或不兼容时使用 CPU。").font(.footnote).foregroundStyle(.secondary)
            }
            Divider()
            Toggle("充电时在后台补充索引", isOn: $backgroundIndex)
                .onChange(of: backgroundIndex) { _, on in if !on { OfflineMaintenance.cancel() } }
            Text("由系统安排。仅在允许本机搜索且文件可读取时运行，模型下载留在前台。")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("停笔后更新索引", selection: $interval) {
                ForEach([15, 30, 60], id: \.self) { seconds in Text("\(seconds) 秒").tag(seconds) }
            }
            Text("只处理变化的笔迹。省电、低电量或设备过热时暂停识别。")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("本机校对记录") {
                Button("清空当前空间的校对与术语", role: .destructive) { confirm = true }
                    .confirmationDialog("清空当前空间的校对与术语？", isPresented: $confirm, titleVisibility: .visible) {
                        Button("清空", role: .destructive) {
                            do { try InkCorrections().save(book); documents.retry += 1 }
                            catch { issue = error.localizedDescription }
                        }
                    }
                if let issue { Text(issue).font(.footnote) }
            }
        }
    }

    @ViewBuilder private var google: some View {
        let tag = InkOptions.googleTag(language)
        Text("笔画在设备上识别。语言包从 Google 下载，SDK 可能发送诊断数据。未安装时使用系统识别。")
            .font(.footnote).foregroundStyle(.secondary)
        if let progress = pack.progress {
            ProgressView(progress)
            Text(pack.activeTag ?? "").font(.caption)
        } else if DigitalInkReader.installed(tag) {
            HStack {
                Label(tag, systemImage: "checkmark.circle")
                Spacer()
                Button("删除语言包", role: .destructive) {
                    Task {
                        do {
                            try await DigitalInkReader.remove(tag)
                            revision = UUID().uuidString
                        } catch { pack.issue = error.localizedDescription }
                    }
                }
            }
        } else {
            Button { pack.start(tag) } label: { Label("下载语言包 · \(tag)", systemImage: "arrow.down.circle") }
                .disabled(paused)
        }
        if let issue = pack.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
    }
}

struct VersionSettings: View {
    private struct Release: Decodable { let tag_name: String }
    private static let project = "duyufansh2008/Goodnotebility"
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    @State private var checking = false
    @State private var message: String?
    @State private var next: URL?

    var body: some View {
        SettingsCard("关于") {
            LabeledContent("当前版本") { Text(verbatim: "\(version) (\(build))").monospacedDigit() }
            Divider()
            HStack {
                Button("检查更新") { Task { await check() } }
                    .disabled(checking).accessibilityIdentifier("check-for-updates")
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                if let next { Link("查看新版", destination: next) }
            }.frame(minHeight: 44)
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    @MainActor private func check() async {
        guard !checking, let api = URL(string: "https://api.github.com/repos/\(Self.project)/releases/latest") else { return }
        checking = true
        message = nil
        next = nil
        defer { checking = false }
        do {
            var request = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
            guard tag.range(of: #"^ios-v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
                throw URLError(.cannotParseResponse)
            }
            let latest = String(tag.dropFirst(5))
            if version.compare(latest, options: .numeric) == .orderedAscending {
                message = String(localized: "发现新版本 \(latest)")
                next = URL(string: "https://github.com/\(Self.project)/releases/tag/\(tag)")
            } else { message = String(localized: "已是最新版本") }
        } catch { message = String(localized: "无法检查更新，请稍后再试。") }
    }
}

import SwiftUI
import PDFKit
import TipKit
import Translation
import VisionKit

extension View {
    // Standard TextEditors already own a coordinator. Keep their existing undo,
    // selection and text storage, enabling full results only on capable devices.
    @ViewBuilder func studyWritingTools() -> some View {
        if #available(iOS 18.2, *), UIWritingToolsCoordinator.isWritingToolsAvailable {
            self.writingToolsBehavior(.complete)
        } else { self }
    }
}

struct ExcerptTip: Tip {
    var title: Text { Text("摘录题干", tableName: "Documents") }
    var message: Text? { Text("在上方长按选字，再点「使用选区」。也可以直接编辑下方文字。", tableName: "Documents") }
    var image: Image? { Image(systemName: "text.viewfinder") }
    var options: [any TipOption] { [Tips.MaxDisplayCount(2)] }
}

private struct InteractivePage: UIViewRepresentable {
    let image: UIImage
    let interaction: ImageAnalysisInteraction
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.isUserInteractionEnabled = true
        view.addInteraction(interaction)
        interaction.preferredInteractionTypes = .textSelection
        return view
    }
    func updateUIView(_ view: UIImageView, context: Context) {}
}

struct StudyPage: View {
    let source: BoardBlock
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var interaction = ImageAnalysisInteraction()
    @State private var text = ""
    @State private var busy = true
    @State private var warning: String?
    @State private var selectionReady = false
    @State private var edited = false
    @FocusState private var editing: Bool
    private let tip = ExcerptTip()

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let image {
                    InteractivePage(image: image, interaction: interaction)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(Text("当前页预览", tableName: "Documents"))
                }
                if busy { ProgressView("正在本机识别") }
                if selectionReady && !editing { TipView(tip) }
                if let warning { Text(warning).font(.footnote).foregroundStyle(.secondary) }
                HStack {
                    if selectionReady {
                        Button("使用选区") {
                            let selected = interaction.selectedText
                            guard !selected.isEmpty else {
                                warning = String(localized: "请先在图片中长按选字", table: "Documents")
                                return
                            }
                            edited = true
                            warning = nil
                            text = selected
                            tip.invalidate(reason: .actionPerformed)
                        }
                    }
                    Spacer()
                    if #available(iOS 18, *) {
                        TranslateExcerpt(text: text) { value in
                            edited = true
                            text = value
                        }
                    }
                }
                TextEditor(text: Binding(get: { text }, set: { edited = true; text = $0 }))
                    .studyWritingTools().focused($editing).accessibilityLabel(Text("摘录文字", tableName: "Documents"))
                    .scrollContentBackground(.hidden).padding(8)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                    .frame(minHeight: 96, maxHeight: editing ? .infinity : 180)
                if text.utf16.count > 16000 { Text("文字超过 16000 字符").foregroundStyle(.red) }
            }
            .padding().navigationTitle("实况文本与翻译").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("插入文字") { insert(text); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.utf16.count > 16000)
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        defer { busy = false }
        var page = source
        page.mode = "single"
        page.pageInk = nil
        if page.kind == .pdf {
            let bytes = page.data, index = page.page
            do {
                let embedded = try await Task.detached(priority: .userInitiated) {
                    let document = try Documents.extractionPDF(bytes)
                    guard (0..<document.pageCount).contains(index), let requested = document.page(at: index)
                    else { throw DocumentError.invalid }
                    return requested.string ?? ""
                }.value
                guard !Task.isCancelled else { return }
                if !edited { text = embedded.trimmingCharacters(in: .whitespacesAndNewlines) }
            } catch {
                guard !Task.isCancelled else { return }
                warning = (error as? DocumentError) == .pdfExtraction
                    ? String(localized: "此文档不允许复制文字", table: "Documents") : error.localizedDescription
                return
            }
        }
        let rendered = await DocumentRasterizer.shared.image(page, preferredEdge: 1920)
        guard !Task.isCancelled else { return }
        guard let preview = rendered else { warning = DocumentError.invalid.localizedDescription; return }
        image = preview
        if ImageAnalyzer.isSupported {
            do {
                let analysis = try await ImageAnalyzer().analyze(preview, configuration: .init([.text]))
                guard !Task.isCancelled else { return }
                interaction.analysis = analysis
                selectionReady = !analysis.transcript.isEmpty
                if !edited && text.isEmpty { text = analysis.transcript }
            } catch { if !Task.isCancelled && !edited && text.isEmpty { warning = error.localizedDescription } }
        } else if !edited, text.isEmpty, let bitmap = preview.cgImage {
            // Older iPads can use Vision OCR without supporting Live Text selection.
            // Reuse only this permitted preview; no search index, download or tutor session.
            do {
                let transcript = try await withThrowingTaskGroup(of: String.self) { group in
                    group.addTask(priority: .userInitiated) {
                        try BoardSearchIndex.tutorText(bitmap, separator: "\n")
                    }
                    return try await group.next() ?? ""
                }
                guard !Task.isCancelled, !edited, text.isEmpty else { return }
                text = transcript
            } catch {
                guard !Task.isCancelled, !edited, text.isEmpty else { return }
                warning = error is CancellationError
                    ? searchText("暂时停止识别，退出省电模式或待设备降温后继续。")
                    : error.localizedDescription
            }
        }
        if !Task.isCancelled && !edited && text.isEmpty && warning == nil { warning = searchText("没有识别到文字") }
    }
}

@available(iOS 18, *)
struct TranslateExcerpt: View {
    let text: String
    let adopt: (String) -> Void
    @State private var presenting = false
    var body: some View {
        Button("翻译", systemImage: "translate") { presenting = true }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.utf16.count > 16000)
            .sheet(isPresented: $presenting) { TranslationPreview(source: text, adopt: adopt) }
    }
}

@available(iOS 18, *)
private struct TranslationPreview: View {
    private enum Outcome: Sendable { case translated(String), failed(String) }
    let source: String
    let adopt: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target = "zh-Hans"
    @State private var output = ""
    @State private var config: TranslationSession.Configuration?
    @State private var error: String?
    @State private var running = false
    var body: some View {
        NavigationStack {
            Form {
                Section("原文") { Text(source).textSelection(.enabled).lineLimit(8) }
                Section {
                    Picker("译为", selection: $target) {
                        Text("简体中文").tag("zh-Hans")
                        Text("繁體中文").tag("zh-Hant")
                        Text("English").tag("en")
                        Text("日本語").tag("ja")
                    }.disabled(running).onChange(of: target) { _, _ in output = ""; error = nil; config = nil }
                    if running { ProgressView() }
                    else {
                        Button("开始翻译") {
                            error = nil
                            running = true
                            if config != nil { config?.invalidate() }
                            else { config = .init(source: nil, target: Locale.Language(identifier: target)) }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.secondary) }
                } footer: { Text("翻译在设备上完成。首次使用时系统可能需要下载语言包。", tableName: "Documents") }
                if !output.isEmpty {
                    Section("译文") { TextEditor(text: $output).studyWritingTools().frame(minHeight: 120) }
                }
            }
            .navigationTitle("翻译").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用译文") { adopt(output); dismiss() }.disabled(output.isEmpty || running || output.utf16.count > 16000)
                }
            }
            .translationTask(config) { @Sendable [source] session in
                // The session belongs to this translation task. Only the resulting
                // text (or failure description) is transferred to the UI actor.
                let outcome: Outcome
                do {
                    outcome = .translated(try await session.translate(source).targetText)
                } catch {
                    outcome = .failed(error.localizedDescription)
                }
                await MainActor.run {
                    defer { running = false }
                    guard !Task.isCancelled else { return }
                    switch outcome {
                    case .translated(let text): output = text
                    case .failed(let message): error = message
                    }
                }
            }
        }
    }
}

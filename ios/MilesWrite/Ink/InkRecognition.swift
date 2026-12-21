import PencilKit
import SwiftUI

struct InkRecognition: View {
    let book: Notebook
    let drawing: PKDrawing
    let rect: CGRect
    let title: (String) -> Void
    let insert: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("lowPower") private var lowPower = false

    @State private var restricted = Self.energyRestricted
    @State private var busy = false
    @State private var prepared = false
    @State private var error: String?
    @State private var text = ""
    @State private var retry = 0
    @State private var completedRetry = -1
    @State private var original: UIImage?
    @State private var candidates = [String]()
    @State private var undo: InkCorrections?
    @State private var saving = false
    @State private var status: String?

    private struct Request: Equatable {
        let retry: Int
        let canStart: Bool
    }
    private static var energyRestricted: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || [.critical, .serious].contains(info.thermalState)
    }
    private var request: Request {
        Request(retry: retry, canStart: !lowPower && !restricted && phase == .active)
    }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if let original {
                    Image(uiImage: original).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 90).background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(Text("原笔迹", tableName: "Canvas"))
                }
                if prepared {
                    if candidates.count > 1 {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(candidates, id: \.self) { value in
                                    Button { text = value } label: { Text(value).lineLimit(1).truncationMode(.tail).frame(maxWidth: 260) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                    TextEditor(text: $text).studyWritingTools()
                        .font(.body).autocorrectionDisabled()
                        .accessibilityLabel(searchText("识别结果"))
                        .scrollContentBackground(.hidden).padding(8)
                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                    HStack {
                        Text("\(text.utf16.count) / 16000")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(text.utf16.count > 16000 ? Color.red : .secondary)
                        Spacer()
                        if busy || saving { ProgressView().controlSize(.small) }
                        if #available(iOS 18, *) {
                            TranslateExcerpt(text: trimmed) { value in
                                dismiss()
                                insert(value)
                            }
                        }
                        Menu("校对") {
                            Button("仅修正此处") { correct(remember: false) }.disabled(trimmed.isEmpty)
                            Button("修正并记为本机术语") { correct(remember: true) }
                                .disabled(trimmed.isEmpty || trimmed.count > 48)
                            if let undo {
                                Button("撤销校对") {
                                    do {
                                        try undo.save(book)
                                        self.undo = nil
                                        Task(priority: LocalWorkScheduler.automaticIndexPriority()) {
                                            if InkOptions.enabled { await BoardSearchIndex.shared.warm(book) }
                                        }
                                        status = String(localized: "已撤销校对", table: "Canvas")
                                    } catch { status = error.localizedDescription }
                                }
                            }
                            Button("重新识别") { retry += 1 }
                        }.disabled(saving || busy || !request.canStart || text.utf16.count > 16000)
                    }
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                    HStack(spacing: 6) {
                        Button("用作标题") {
                            let name = String((trimmed.split(whereSeparator: \.isNewline).first ?? "").prefix(100))
                            title(name)
                            dismiss()
                        }.disabled(trimmed.isEmpty)
                        Spacer()
                        Button(searchText("复制文字")) {
                            UIPasteboard.general.string = text
                            dismiss()
                        }.buttonStyle(.bordered).disabled(trimmed.isEmpty)
                        Button(searchText("插入文字")) {
                            let value = trimmed
                            dismiss()
                            insert(value)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(trimmed.isEmpty || text.utf16.count > 16000)
                    }
                } else if lowPower || restricted {
                    Text(searchText("暂时停止识别，退出省电模式或待设备降温后继续。"))
                } else if let error {
                    Text(error)
                    Button(searchText("重新加载")) { retry += 1 }
                } else if busy {
                    ProgressView(searchText("正在本机识别"))
                }
            }
            .padding(20)
            .frame(maxWidth: 600, maxHeight: .infinity)
            .navigationTitle(searchText("识别手写文字"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(searchText("取消")) { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            restricted = Self.energyRestricted
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            restricted = Self.energyRestricted
        }
        .task(id: request) { await read(request) }
    }

    @MainActor
    private func correct(remember: Bool) {
        saving = true
        let value = trimmed
        Task {
            defer { saving = false }
            do {
                undo = try await BoardSearchIndex.shared.correct(book, drawing: drawing, rect: rect, text: value, remember: remember)
                status = String(localized: "已在本机修正，原稿不变", table: "Canvas")
            } catch SearchModelError.changed {
                status = String(localized: "请保留原来的行数，或一次圈选一行。", table: "Canvas")
            } catch { status = error.localizedDescription }
        }
    }

    @MainActor
    private func read(_ key: Request) async {
        guard key.canStart, key.retry != completedRetry else { busy = false; return }
        busy = true
        error = nil
        defer { if !Task.isCancelled { busy = false } }
        do {
            let worker = BoardSearchIndex.shared
            if original == nil {
                let sample = drawing
                let image = await Task.detached { InkOptions.bitmap(sample) }.value
                if let image { original = UIImage(cgImage: image) }
            }
            let result = try await worker.readings(drawing, rect: rect, book: book)
            guard request == key, !Task.isCancelled else { return }
            completedRetry = key.retry
            if !prepared { text = result.first ?? "" }
            candidates = result
            if prepared && !result.contains(text) { candidates.insert(text, at: 0) }
            status = result.isEmpty ? searchText("没有识别到文字") : nil
            prepared = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription; status = error.localizedDescription }
        }
    }
}

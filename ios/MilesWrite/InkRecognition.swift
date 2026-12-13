import PencilKit
import SwiftUI

struct InkRecognition: View {
    let drawing: PKDrawing
    let rect: CGRect
    let insert: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("localOCR") private var enabled = false
    @AppStorage("searchOCRModel") private var model = SearchModel.initial
    @AppStorage("lowPower") private var lowPower = false

    @State private var restricted = Self.energyRestricted
    @State private var busy = false
    @State private var prepared = false
    @State private var progress: Double?
    @State private var error: String?
    @State private var text = ""
    @State private var retry = 0

    private struct Request: Equatable {
        let model: SearchModel
        let retry: Int
        let canStart: Bool
    }
    private static var energyRestricted: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || [.critical, .serious].contains(info.thermalState)
    }
    private var request: Request {
        Request(model: model, retry: retry, canStart: enabled && !lowPower && !restricted && phase == .active)
    }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if prepared {
                    TextEditor(text: $text)
                        .font(.body).autocorrectionDisabled()
                        .accessibilityLabel(searchText("识别结果"))
                        .scrollContentBackground(.hidden).padding(8)
                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                    Text("\(text.utf16.count) / 16000")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(text.utf16.count > 16000 ? Color.red : .secondary)
                    HStack {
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
                } else if !enabled {
                    Text(searchText("识别只在本机进行。首次使用所选模型可能需要下载文件。"))
                    Picker(searchText("识别模型"), selection: $model) {
                        ForEach(SearchModel.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Button(searchText("启用本机搜索并识别")) { enabled = true }
                        .buttonStyle(.borderedProminent)
                } else if lowPower || restricted {
                    Text(searchText("暂时停止识别，退出省电模式或待设备降温后继续。"))
                } else if let error {
                    Text(error)
                    Button(searchText("重新加载")) { retry += 1 }
                } else if busy {
                    if let progress {
                        ProgressView(value: progress, total: 1) {
                            Text(searchText("正在准备识别文件 · %d%%", Int(progress * 100)))
                        }
                    } else {
                        ProgressView(searchText("正在本机识别"))
                    }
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
        .presentationDetents([.medium, .large])
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            restricted = Self.energyRestricted
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            restricted = Self.energyRestricted
        }
        .task(id: request) { await read(request) }
    }

    @MainActor
    private func read(_ key: Request) async {
        guard !prepared, key.canStart else { return }
        busy = true
        progress = key.model == .vision ? nil : 0
        error = nil
        defer { if !Task.isCancelled { busy = false } }
        do {
            let worker = BoardSearchIndex.shared
            try await worker.prepare(key.model) { fraction in
                Task { @MainActor in
                    if request == key && progress != nil { progress = fraction }
                }
            }
            try Task.checkCancellation()
            progress = nil
            let transcript = try await worker.transcribe(drawing, rect: rect, model: key.model)
            guard request == key, !Task.isCancelled else { return }
            if transcript.isEmpty {
                error = searchText("没有识别到文字")
            } else {
                text = transcript
                prepared = true
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

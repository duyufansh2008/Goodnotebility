import PencilKit
import SwiftUI

struct InkRecognition: View {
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
                if prepared {
                    TextEditor(text: $text)
                        .font(.body).autocorrectionDisabled()
                        .accessibilityLabel(searchText("识别结果"))
                        .scrollContentBackground(.hidden).padding(8)
                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                    HStack {
                        Text("\(text.utf16.count) / 16000")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(text.utf16.count > 16000 ? Color.red : .secondary)
                        Spacer()
                    }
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
        error = nil
        defer { if !Task.isCancelled { busy = false } }
        do {
            let worker = BoardSearchIndex.shared
            let result = try await worker.transcribe(drawing, rect: rect)
            guard request == key, !Task.isCancelled else { return }
            if result.isEmpty {
                error = searchText("没有识别到文字")
            } else {
                text = result
                prepared = true
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

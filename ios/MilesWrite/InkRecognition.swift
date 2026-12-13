import PencilKit
import SwiftUI

struct InkRecognition: View {
    let drawing: PKDrawing
    let rect: CGRect
    var workspace = ""
    let insert: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("localOCR") private var enabled = false
    @AppStorage("searchOCRModel") private var model = SearchModel.initial
    @AppStorage("lowPower") private var lowPower = false

    @State private var restricted = Self.energyRestricted
    @State private var busy = false
    @State private var prepared = false
    @State private var progress: SearchTransfer?
    @State private var error: String?
    @State private var text = ""
    @State private var retry = 0
    @State private var mode = SearchTemporal.Mode.mixed
    @State private var transcript = InkTranscript()
    @State private var correctionMessage = ""
    @State private var confirmReset = false
    @State private var confirmLearning = false
    @State private var saving = false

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
    private var changed: Bool { prepared && text != transcript.text }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if enabled && model == .temporal && !lowPower && !restricted {
                    Picker(searchText("笔迹类型"), selection: $mode) {
                        ForEach(SearchTemporal.Mode.allCases, id: \.self) { option in
                            Text(searchText(option.rawValue)).tag(option)
                        }
                    }.pickerStyle(.segmented).disabled(changed || saving)
                        .onChange(of: mode) { _, _ in restart() }
                }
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
                        if model == .temporal { correctionTools }
                    }
                    if !correctionMessage.isEmpty {
                        Text(correctionMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button(searchText("复制文字")) {
                            acceptResult()
                            UIPasteboard.general.string = text
                            dismiss()
                        }.buttonStyle(.bordered).disabled(trimmed.isEmpty)
                        Button(searchText("插入文字")) {
                            acceptResult()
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
                        SearchTransferView(transfer: progress)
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
                if enabled {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Picker(searchText("识别模型"), selection: $model) {
                                ForEach(SearchModel.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                        } label: {
                            Label(searchText("识别模型"), systemImage: "cpu")
                        }.disabled(changed || saving)
                    }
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
        .onChange(of: model) { _, _ in restart() }
        .confirmationDialog(searchText("仅在本机记住改字和归一化笔形？"), isPresented: $confirmLearning,
                            titleVisibility: .visible) {
            Button(searchText("记住修正")) { updateCorrections(reset: false) }
        } message: {
            Text(searchText("仅记住字数与笔形一一对应的改字。自动模式和本机搜索会优先使用，最多保留 96 个。"))
        }
        .confirmationDialog(searchText("清除当前空间记住的改字？"), isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button(searchText("清除本机改字"), role: .destructive) { updateCorrections(reset: true) }
        }
    }

    private var correctionTools: some View {
        Menu {
            ForEach(transcript.lines.indices, id: \.self) { index in
                let line = transcript.lines[index]
                if !line.choices.isEmpty {
                    Menu(searchText("第 %d 行", index + 1) + " · " + String(line.text.prefix(18))) {
                        ForEach(line.choices.indices, id: \.self) { i in
                            Button(line.choices[i]) {
                                var rows = text.components(separatedBy: "\n")
                                guard rows.indices.contains(index) else { return }
                                rows[index] = line.choices[i]
                                text = rows.joined(separator: "\n")
                                correctionMessage = ""
                            }
                        }
                    }
                }
            }
            Divider()
            Button(searchText("记住修正")) { confirmLearning = true }
                .disabled(transcript.changedGlyphs(text).isEmpty)
            Button(searchText("恢复识别结果")) { text = transcript.text; correctionMessage = "" }
                .disabled(!changed)
            Button(searchText("清除本机改字"), role: .destructive) { confirmReset = true }
        } label: {
            Label(searchText("候选与纠错"), systemImage: "character.cursor.ibeam").font(.subheadline)
        }.disabled(saving)
    }

    private func updateCorrections(reset: Bool) {
        let revised = text
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let worker = BoardSearchIndex.shared
                if reset {
                    try await worker.resetCorrections(workspace: workspace)
                    correctionMessage = searchText("本机改字已清除")
                } else {
                    try await worker.memorize(transcript, revised: revised, workspace: workspace)
                    correctionMessage = searchText("已在本机记住修正")
                }
            } catch { correctionMessage = error.localizedDescription }
        }
    }

    private func acceptResult() {
        guard model == .temporal, InkTrainer.enabled else { return }
        let accepted = text, profile = workspace, original = transcript
        Task { await BoardSearchIndex.shared.accepted(original, revised: accepted, workspace: profile) }
    }

    private func restart() {
        guard !changed else { return }
        prepared = false
        correctionMessage = ""
        retry += 1
    }

    @MainActor
    private func read(_ key: Request) async {
        guard !prepared, key.canStart else { return }
        busy = true
        progress = key.model == .vision ? nil : SearchTransfer(phase: .checking)
        error = nil
        defer { if !Task.isCancelled { busy = false } }
        do {
            let worker = BoardSearchIndex.shared
            try await worker.prepare(key.model) { value in
                Task { @MainActor in
                    if request == key && progress != nil { progress = value }
                }
            }
            try Task.checkCancellation()
            progress = nil
            let result = try await worker.transcript(drawing, rect: rect, model: key.model, mode: mode, workspace: workspace)
            guard request == key, !Task.isCancelled else { return }
            if result.text.isEmpty {
                error = searchText("没有识别到文字")
            } else {
                transcript = result
                text = result.text
                prepared = true
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

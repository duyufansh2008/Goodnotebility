import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A rendered excerpt, never the picked archive. A cancelled or dismissed view
/// releases ownership; Quick Look's data source retains it until UIKit is done.
private final class BackupPreviewFile: Sendable {
    let url: URL
    private let directory: URL

    init(png: Data) throws {
        let fm = FileManager.default
        directory = fm.temporaryDirectory.appendingPathComponent("mw-cover-" + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("Preview.png")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        do { try png.write(to: url, options: [.withoutOverwriting, .completeFileProtection]) }
        catch { try? fm.removeItem(at: directory); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct BackupPreviewPanel: View {
    private struct Selection: Identifiable {
        let id = UUID()
        let url: URL
    }
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var picking = false
    @State private var offeredPicker = false
    @State private var selected: Selection?
    @State private var output: BackupPreviewFile?
    @State private var failed = false

    private func label(_ key: String) -> String {
        NSLocalizedString(key, tableName: "FilePanel", comment: "")
    }

    var body: some View {
        NavigationStack {
            Group {
                if let output {
                    VStack(spacing: 6) {
                        QuickReader(url: output.url, previewOwner: output)
                            .id(output.url)
                        Text(label("仅显示笔迹、文字和小表格。分页笔记显示首页，白板显示保存时的视野。"))
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                    }
                } else if failed || selected == nil {
                    ContentUnavailableView {
                        Label(label(failed ? "无法预览这个备份" : "选择笔记备份"), systemImage: "doc.viewfinder")
                    } description: {
                        Text(label(failed
                            ? "支持已下载、8 MB 以内的可编辑备份。空白、复杂笔记或含不可预览附件的页面不会生成预览。原文件没有改变。"
                            : "只读预览，不会导入、恢复或修改笔记。"))
                    } actions: {
                        Button(label("选择备份文件")) { picking = true }
                    }
                } else {
                    ProgressView(label("正在读取预览"))
                }
            }
            .navigationTitle(label("预览备份（不导入）"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(label("关闭预览"), action: close) }
            }
        }
        .task {
            if !offeredPicker { offeredPicker = true; picking = true }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(exportedAs: "bar.miles.write.board")]) { result in
            switch result {
            case .success(let url):
                output = nil
                failed = false
                selected = Selection(url: url)
            case .failure(let error):
                if (error as NSError).domain != NSCocoaErrorDomain ||
                    (error as NSError).code != NSUserCancelledError { failed = true }
            }
        }
        .task(id: selected?.id) {
            guard let selection = selected else { return }
            do {
                let item = try await NotebookBackup.background {
                    let png = try NotebookBackup.withGrant(selection.url) { try ShelfCheckpoint.portableCover(selection.url) }
                    try Task.checkCancellation()
                    return try BackupPreviewFile(png: png)
                }
                try Task.checkCancellation()
                guard selection.id == selected?.id else { return }
                output = item
            } catch {
                if !Task.isCancelled, selection.id == selected?.id { failed = true }
            }
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { selected = nil; output = nil; close() }
        }
    }
}

struct QuickReader: UIViewControllerRepresentable {
    let url: URL
    fileprivate var previewOwner: BackupPreviewFile?

    init(url: URL) { self.url = url }

    fileprivate init(url: URL, previewOwner: BackupPreviewFile) {
        self.url = url
        self.previewOwner = previewOwner
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        private let previewOwner: BackupPreviewFile?
        fileprivate init(_ url: URL, owner: BackupPreviewFile?) { self.url = url; self.previewOwner = owner }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url, owner: previewOwner) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

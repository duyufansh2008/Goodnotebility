import PDFKit
import SwiftUI

/// The scene restoration payload is a random ticket only. A reference cannot
/// re-open a private file on launch or write page changes back to the original.
@MainActor
struct ReferenceWindow: View {
    private struct Snapshot {
        let item: BoardBlock
        let book: UUID
        let workspace: String
        let generation: UInt64
    }
    private static var waiting: [UUID: Snapshot] = [:]
    static func offer(_ item: BoardBlock, book: UUID, workspace: String, generation: UInt64) -> UUID {
        let id = UUID()
        waiting[id] = Snapshot(item: item, book: book, workspace: workspace, generation: generation)
        Task {
            try? await Task.sleep(for: .seconds(20))
            waiting[id] = nil
        }
        return id
    }

    let ticket: UUID?
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @State private var snapshot: Snapshot?
    @State private var pdf: PDFDocument?
    @State private var page = 0
    @State private var position = ReaderPosition()
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    private func authorized(_ value: Snapshot) -> Bool {
        !account.workspaceLocked && value.workspace == library.workspace &&
        value.generation == account.generation && library.books.contains { $0.id == value.book && !$0.archived }
    }
    private var valid: Bool { snapshot.map(authorized) == true }

    private func pageControls(count: Int) -> some View {
        let selection = Binding<Double>(get: { Double(page) }, set: { page = Int($0) })
        return HStack {
            Text("只读快照").foregroundStyle(.secondary)
            if count > 1 {
                Slider(value: selection, in: 0...Double(count - 1), step: 1)
                    .accessibilityLabel(Text("页码", tableName: "Documents"))
            }
            PageNumberInput(count: count, current: page, label: "\(page + 1) / \(count)", pdf: true) { next in
                guard valid, self.pdf?.pageCount == count else { return }
                page = next
            }
        }.padding().background(.regularMaterial)
    }

    var body: some View {
        NavigationStack {
            Group {
                if valid, let snapshot, let pdf {
                    PDFReader(document: pdf, page: $page, mode: "single",
                              ink: snapshot.item.pageInk ?? [:], position: position, mark: nil)
                        .navigationTitle(snapshot.item.title)
                        .safeAreaInset(edge: .bottom) { pageControls(count: pdf.pageCount) }
                } else if loading { ProgressView() }
                else { ContentUnavailableView("请从画板重新打开参考资料", systemImage: "doc") }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
        }
        .privacySensitive()
        .task(id: ticket) {
            defer { loading = false }
            guard let ticket, let value = Self.waiting.removeValue(forKey: ticket), authorized(value),
                  let document = try? Documents.document(value.item.data) else { return }
            page = min(max(value.item.page, 0), document.pageCount - 1)
            snapshot = value
            pdf = document
        }
        .onChange(of: valid) { _, allowed in
            if !allowed { snapshot = nil; pdf = nil; dismiss() }
        }
    }
}

/// Displayed numbers are one-based. Reader locations and sheet offsets are zero-based.
struct PageNumberInput: View {
    let count: Int
    let current: Int
    let label: String
    let pdf: Bool
    let turn: (Int) -> Void
    @State private var editing = false
    @State private var value = ""

    nonisolated static func index(_ input: String, count: Int) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.allSatisfy({ $0.isNumber }),
              let number = Int(text), number > 0, number <= count else { return nil }
        return number - 1
    }

    var body: some View {
        Button {
            value = ""
            editing = true
        } label: {
            Text(verbatim: label).monospacedDigit()
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(count < 2)
        .accessibilityLabel(pdf ? Text("跳到 PDF 文件页", tableName: "Documents") : Text("跳到指定页", tableName: "Documents"))
        .accessibilityValue(Text("第 \(current + 1) 页，共 \(count) 页"))
        .alert(pdf ? String(localized: "跳到 PDF 文件页", table: "Documents") : String(localized: "跳到指定页", table: "Documents"),
               isPresented: $editing) {
            TextField(String(localized: "页码", table: "Documents"), text: $value).keyboardType(.numberPad)
            Button(String(localized: "前往", table: "Documents")) {
                if let target = Self.index(value, count: count) { turn(target) }
            }.disabled(Self.index(value, count: count) == nil)
            Button("取消", role: .cancel) {}
        } message: {
            Text("输入 1 到 \(count) 之间的页码", tableName: "Documents")
        }
    }
}

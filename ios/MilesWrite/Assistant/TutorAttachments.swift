import Observation
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Keep a reviewed image paired with exactly the canvas state and region it depicts.
struct TutorCanvasCapture {
    let image: UIImage
    let context: String
    let area: CGRect?
    let board: Board?

    @MainActor
    init?(focus: TutorFocus?, blocks: () -> [BoardBlock], viewport: () -> CGRect?,
          snapshot: () -> UIImage?, inkContext: () -> String, board: @MainActor () -> Board?) {
        if let focus {
            let allowsPaper = focus.includesPaper && TutorSources.permitsCanvasCapture(blocks(), in: focus.paperRect)
            image = allowsPaper ? focus.image : focus.selectionImage
            context = focus.context
            area = nil
        } else {
            let reviewedArea = viewport()
            guard TutorSources.permitsCanvasCapture(blocks(), in: reviewedArea), let screenshot = snapshot() else { return nil }
            image = screenshot
            context = inkContext()
            area = reviewedArea
        }
        self.board = board()
    }
}

/// The original multi-page document is held only for local page selection.
/// Only the reviewed previews and their label enter the composer.
@MainActor @Observable
final class TutorAttachments {
    private let scope: TutorHistoryTicket.Scope?
    @ObservationIgnored private var awaitingFile = false
    var photo: PhotosPickerItem?
    var picking = false
    var showingPages = false
    private(set) var name = ""
    private(set) var pages: [String] = []
    private(set) var item: BoardBlock?
    private(set) var numbers: [Int] = []

    init(scope: TutorHistoryTicket.Scope? = nil) {
        self.scope = scope
    }

    func isCurrent(_ current: TutorAttachments, in active: TutorHistoryTicket.Scope?) -> Bool {
        self === current && scope != nil && scope == active
    }

    func pickFile(in active: TutorHistoryTicket.Scope?) {
        guard let scope, scope == active else { return }
        awaitingFile = true
        picking = true
    }

    // SwiftUI can reset the presentation binding before it delivers the result.
    func consumeFile(_ current: TutorAttachments, in active: TutorHistoryTicket.Scope?) -> Bool {
        defer { awaitingFile = false }
        return awaitingFile && isCurrent(current, in: active)
    }

    func compose(_ message: String) -> TutorInput {
        let pageList = numbers.map { String($0) }.joined(separator: ", ")
        let label = numbers.isEmpty ? name : name + " · " + pageList
        return TutorInput(text: message, name: label, pages: pages)
    }

    func restore(_ input: TutorInput) {
        name = input.name
        pages = input.pages
        item = nil
        numbers = []
    }

    func clear() {
        photo = nil
        awaitingFile = false
        picking = false
        showingPages = false
        name = ""
        pages = []
        item = nil
        numbers = []
    }

    func paste(question: String) throws {
        let clipboard = UIPasteboard.general
        if let data = clipboard.data(forPasteboardType: UTType.pdf.identifier) {
            guard data.count <= Documents.maxBytes else { throw DocumentError.large }
            try select(BoardBlock(kind: .pdf, data: data), name: String(localized: "粘贴的 PDF", table: "Assistant"), question: question)
        } else if let image = clipboard.image {
            try selectImage(image, name: String(localized: "粘贴的图片"))
        } else { throw TutorError(String(localized: "剪贴板中没有图片或 PDF。", table: "Assistant")) }
    }

    func selectImage(_ image: UIImage, name: String) throws {
        pages = [try Tutor.image(image)]
        self.name = name
        item = nil
        numbers = []
    }

    func select(_ document: BoardBlock, name: String, question: String) throws {
        let count = Documents.pageCount(document)
        let chosen = TutorSources.requestedPages(question).filter { $0 > 0 && $0 <= count }
        try preview(document, selection: chosen.isEmpty ? [1] : chosen)
        self.name = name
        item = count > 1 ? document : nil
        if count > 1 { showingPages = true }
    }

    func preview(_ document: BoardBlock, selection: [Int]) throws {
        pages = try Tutor.previews(document, pages: selection)
        numbers = selection
    }

    func removePage(at index: Int) {
        guard pages.indices.contains(index) else { return }
        pages.remove(at: index)
        if numbers.indices.contains(index) { numbers.remove(at: index) }
    }
}

struct TutorAttachmentReview: View {
    let attachments: TutorAttachments
    @State private var selection = ""
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let item = attachments.item {
                        let total = Documents.pageCount(item)
                        Text("共 \(total) 页，输入要附加的页码").font(.headline)
                        HStack {
                            TextField("页码，例如 5, 32", text: $selection)
                                .textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                            Button("预览") {
                                let parts = selection.split(whereSeparator: { ",，、 ".contains($0) })
                                let selected = parts.compactMap { Int($0) }
                                guard !parts.isEmpty, Set(selected).count == parts.count,
                                      selected.allSatisfy({ (1...total).contains($0) }) else {
                                    error = String(localized: "请检查页码", table: "Assistant")
                                    return
                                }
                                do {
                                    try attachments.preview(item, selection: selected)
                                    error = ""
                                } catch { self.error = error.localizedDescription }
                            }
                        }.onAppear { selection = attachments.numbers.map { String($0) }.joined(separator: ", ") }
                        if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
                    }
                    ForEach(Array(attachments.pages.enumerated()), id: \.offset) { index, page in
                        if let separator = page.firstIndex(of: ","),
                           let data = Data(base64Encoded: String(page[page.index(after: separator)...])),
                           let image = UIImage(data: data) {
                            VStack {
                                Image(uiImage: image).resizable().scaledToFit()
                                Button(role: .destructive) {
                                    attachments.removePage(at: index)
                                    if attachments.pages.isEmpty { dismiss() }
                                } label: { Label("移除此页", systemImage: "minus.circle") }
                            }
                        }
                    }
                }.padding()
            }
            .navigationTitle(attachments.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

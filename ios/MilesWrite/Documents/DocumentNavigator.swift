import Combine
import PDFKit
import SwiftUI
import UIKit

/// A page button is owned by the search that actually produced its contents,
/// not by the text that happens to be in the search field when it is tapped.
struct ReaderNavigatorSearch {
    struct Request: Equatable {
        let term: String
        private let generation = UUID()

        init(term: String) { self.term = term }
    }

    struct Destination: Equatable {
        let page: Int
        let bounds: CGRect?
    }

    private struct Results {
        let request: Request
        let pages: [Int]
        let marks: [Int: CGRect]
    }

    private(set) var query = ""
    private(set) var request = Request(term: "")
    private var results: Results?
    private var active = true

    init() {}

    var searching: Bool {
        active && !request.term.isEmpty && results?.request != request
    }

    var selectionRequest: Request? { active && !searching ? request : nil }
    var marks: [Int: CGRect] {
        guard active, results?.request == request else { return [:] }
        return results?.marks ?? [:]
    }

    mutating func updateQuery(_ text: String) {
        query = text
        let term = text.tutorTrim
        guard term != request.term else { return }
        // Change ownership synchronously, including A -> B -> A, before the
        // next SwiftUI task starts. Old rows may remain visible but disabled.
        request = Request(term: term)
        if term.isEmpty { results = nil }
    }

    func owns(_ candidate: Request) -> Bool { active && request == candidate }

    mutating func publish(_ candidate: Request, pages: [Int], marks: [Int: CGRect]) {
        guard owns(candidate), !candidate.term.isEmpty else { return }
        results = Results(request: candidate, pages: pages, marks: marks)
    }

    mutating func endVisit() {
        active = false
        results = nil
    }

    mutating func resumeVisit() {
        guard !active else { return }
        request = Request(term: request.term)
        active = true
    }

    func visiblePages(count: Int, filter: Int, block: BoardBlock) -> [Int] {
        let pages = (results?.pages ?? Array(0..<count)).filter { (0..<count).contains($0) }
        if filter == 1 { return pages.filter { block.bookmarks?.contains($0) == true } }
        if filter == 2 { return pages.filter { block.notes[$0] != nil || block.markupInk?[$0] != nil } }
        if filter == 3 { return pages.filter { block.chapterNames?[$0] != nil } }
        return pages
    }

    func destination(_ index: Int, renderedBy owner: Request?, count: Int,
                     filter: Int, block: BoardBlock) -> Destination? {
        guard let owner, selectionRequest == owner,
              visiblePages(count: count, filter: filter, block: block).contains(index) else { return nil }
        return Destination(page: index, bounds: marks[index])
    }
}

struct DocumentNavigator: View {
    @Binding var block: BoardBlock
    let book: Notebook?
    let count: Int
    let chapters: [String]
    let snapshot: URL?
    let jump: (Int, CGRect?) -> Void
    @State private var searchState = ReaderNavigatorSearch()
    @AppStorage("readerThumbnails") private var thumbnails = true
    @State private var readerText = NavigatorTextReader()
    @Environment(\.dismiss) private var dismiss
    @State private var filter = 0
    private var indices: [Int] {
        searchState.visiblePages(count: count, filter: filter, block: block)
    }

    var body: some View {
        let owner = searchState.selectionRequest
        let pages = indices
        NavigationStack {
            VStack(spacing: 8) {
                ReaderNavigatorSearchBar(query: Binding(get: { searchState.query },
                                                       set: { searchState.updateQuery($0) }))
                    .padding(.horizontal, 8)
                Picker("目录", selection: $filter) {
                    Text("页码", tableName: "Documents").tag(0)
                    Text("书签").tag(1)
                    Text("批注").tag(2)
                    if block.chapterNames?.isEmpty == false { Text("章节", tableName: "Documents").tag(3) }
                }.pickerStyle(.segmented).padding(.horizontal)
                if searchState.searching { ProgressView().accessibilityIdentifier("reader-search-progress") }
                if pages.isEmpty && !searchState.searching {
                    ContentUnavailableView("没有符合条件的页面", systemImage: "doc.text.magnifyingglass")
                } else {
                    ScrollViewReader { proxy in
                        Group {
                            if block.kind == .pdf && thumbnails {
                                ScrollView {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 210), spacing: 16)],
                                              spacing: 20) {
                                        ForEach(pages, id: \.self) { index in
                                            Button { select(index, renderedBy: owner) } label: {
                                                ReaderThumbnail(block: block, index: index)
                                            }.buttonStyle(.plain).id(index)
                                            .disabled(owner == nil)
                                            .opacity(owner == nil ? 0.55 : 1)
                                            .accessibilityIdentifier("reader-thumbnail-\(index + 1)")
                                        }
                                    }.padding()
                                }.background(Color(uiColor: .systemGroupedBackground))
                            } else {
                                List(pages, id: \.self) { index in
                                    Button { select(index, renderedBy: owner) } label: {
                                        // Match the full visible row, including the space
                                        // between its text and trailing page indicators.
                                        row(index)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }.id(index)
                                        .disabled(owner == nil)
                                        .opacity(owner == nil ? 0.55 : 1)
                                        .accessibilityIdentifier("reader-page-row-\(index + 1)")
                                }
                            }
                        }.onAppear { proxy.scrollTo(block.page, anchor: .center) }
                         .onChange(of: thumbnails) { _, _ in proxy.scrollTo(block.page, anchor: .center) }
                    }
                }
            }
            .navigationTitle("目录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if block.kind == .pdf {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { thumbnails.toggle() } label: {
                            if thumbnails { Label("文字列表", systemImage: "list.bullet") }
                            else { Label("缩略图", systemImage: "square.grid.2x2") }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { close() } }
            }
            .task(id: searchState.request) { [request = searchState.request] in await search(request) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                // Drop only this navigator's derived state, not its onscreen PDFView or thumbnails.
                Task { await readerText.trim() }
            }
        }
        .onAppear { searchState.resumeVisit() }
        .onDisappear { searchState.endVisit() }
    }

    private func close() {
        searchState.endVisit()
        dismiss()
    }

    private func select(_ index: Int, renderedBy owner: ReaderNavigatorSearch.Request?) {
        guard let destination = searchState.destination(index, renderedBy: owner, count: count,
                                                        filter: filter, block: block) else { return }
        searchState.endVisit()
        jump(destination.page, destination.bounds)
        dismiss()
    }

    private func row(_ index: Int) -> some View {
        HStack {
            Text("第 \(index + 1) 页").monospacedDigit()
            if let title = block.chapterNames?[index] { Text(title).fontWeight(.medium).lineLimit(1) }
            else if let note = block.notes[index], !note.isEmpty { Text(note).foregroundStyle(.secondary).lineLimit(1) }
            else if chapters.indices.contains(index), !chapters[index].hasPrefix("\u{2}") {
                Text(String(chapters[index].prefix(90))).foregroundStyle(.secondary).lineLimit(1)
            } else if block.kind == .pdf {
                PageSummary(source: readerText, snapshot: snapshot, bytes: block.data, index: index)
            }
            Spacer()
            if block.markupInk?[index] != nil { Image(systemName: "pencil.tip") }
            if block.bookmarks?.contains(index) == true { Image(systemName: "bookmark.fill") }
            if searchState.marks[index] != nil { Image(systemName: "pencil.tip").accessibilityLabel("手写批注") }
            if block.page == index { Image(systemName: "checkmark") }
        }
    }

    private func search(_ request: ReaderNavigatorSearch.Request) async {
        let term = request.term
        guard !term.isEmpty, searchState.owns(request), !Task.isCancelled else { return }
        do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
        guard searchState.owns(request), !Task.isCancelled else { return }
        let source = block
        var marked = Set<Int>()
        var markedBounds = [Int: CGRect]()
        if InkOptions.enabled, let book {
            let rows = try? await BoardSearchIndex.shared.search(book, query: BoardSearchIndex.fold(term), recognize: true,
                                                                limit: 2000, cachedOnly: true, source: .annotation, block: source.id)
            guard searchState.owns(request), !Task.isCancelled else { return }
            for hit in rows ?? [] {
                guard let page = hit.page, let bounds = hit.bounds else { continue }
                if marked.insert(page).inserted { markedBounds[page] = bounds }
            }
        }
        let results = await readerText.matches(term, count: count, pdf: source.kind == .pdf,
                                               snapshot: snapshot, bytes: source.data, chapters: chapters,
                                               notes: source.notes, titles: source.chapterNames ?? [:], marked: marked)
        guard !Task.isCancelled, block.id == source.id else { return }
        searchState.publish(request, pages: results, marks: markedBounds)
    }
}

/// A search inside this page picker is a filter, not a second presentation.
/// Keep the native search field inline with the ordinary directory even
/// when an empty query remains focused, without a second search presentation.
/// The list and grid still use the same guarded action.
private struct ReaderNavigatorSearchBar: UIViewRepresentable {
    @Binding var query: String

    func makeCoordinator() -> Coordinator { Coordinator(query: $query) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar(frame: .zero)
        bar.searchBarStyle = .minimal
        bar.placeholder = String(localized: "搜索")
        bar.delegate = context.coordinator
        bar.searchTextField.adjustsFontForContentSizeCategory = true
        bar.searchTextField.returnKeyType = .search
        bar.searchTextField.enablesReturnKeyAutomatically = true
        bar.searchTextField.clearButtonMode = .always
        bar.searchTextField.accessibilityIdentifier = "reader-navigator-search-field"
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        context.coordinator.query = $query
        // Avoid writing into an active input on every body update, including
        // marked text and cursor position while an input method is composing.
        if (bar.text ?? "") != query { bar.text = query }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISearchBar, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: 0))
        return CGSize(width: width, height: max(44, fitted.height,
                                                 uiView.searchTextField.intrinsicContentSize.height + 8))
    }

    static func dismantleUIView(_ bar: UISearchBar, coordinator: Coordinator) {
        bar.delegate = nil
        if bar.searchTextField.isFirstResponder { bar.searchTextField.resignFirstResponder() }
    }

    @MainActor
    final class Coordinator: NSObject, UISearchBarDelegate {
        var query: Binding<String>
        init(query: Binding<String>) { self.query = query }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            // Also called for the system clear button. Change result ownership
            // synchronously before the directory next renders.
            if query.wrappedValue != searchText { query.wrappedValue = searchText }
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            // Return closes the keyboard, not the current query or directory.
            searchBar.searchTextField.resignFirstResponder()
        }
    }
}

// Text summaries and searches share one background parser while this navigator is open.
// PDFView keeps a separate PDFDocument on its own executor. No full-page text is retained here.
private actor NavigatorTextReader {
    private var document: PDFDocument?
    private var summaries = [Int: String]()
    private var searches = 0
    private var trimAfterSearch = false
    private var lastRead = ContinuousClock.now
    private var idleRelease: Task<Void, Never>?

    private func releaseWhenIdle() {
        guard document != nil, searches == 0 else { return }
        lastRead = .now
        let stamp = lastRead
        idleRelease?.cancel()
        idleRelease = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            await self?.releaseIfCurrent(stamp)
        }
    }

    private func releaseIfCurrent(_ stamp: ContinuousClock.Instant) {
        guard stamp == lastRead, searches == 0 else { return }
        document = nil
        idleRelease = nil
    }

    private func open(_ snapshot: URL?, _ bytes: Data?) -> PDFDocument? {
        if document == nil { document = try? Documents.readerPDF(snapshot: snapshot, fallback: bytes) }
        return document
    }

    func trim() {
        idleRelease?.cancel()
        idleRelease = nil
        summaries.removeAll()
        if searches == 0 { document = nil }
        else { trimAfterSearch = true }
    }

    func summary(_ index: Int, snapshot: URL?, bytes: Data?) -> String {
        if let value = summaries[index] { return value }
        guard !Task.isCancelled else { return "" }
        let value = autoreleasepool {
            String((open(snapshot, bytes)?.page(at: index)?.string ?? "").prefix(90))
        }
        summaries[index] = value
        releaseWhenIdle()
        return value
    }

    func matches(_ term: String, count: Int, pdf: Bool, snapshot: URL?, bytes: Data?, chapters: [String],
                 notes: [Int: String], titles: [Int: String], marked: Set<Int>) async -> [Int] {
        guard !Task.isCancelled else { return [] }
        searches += 1
        defer {
            searches -= 1
            if searches == 0 {
                if trimAfterSearch { trimAfterSearch = false; document = nil }
                else { releaseWhenIdle() }
            }
        }
        let reader = pdf ? open(snapshot, bytes) : nil
        var found = [Int]()
        for index in 0..<count {
            guard !Task.isCancelled else { return [] }
            let hit = autoreleasepool {
                let content = chapters.indices.contains(index) ? chapters[index] : reader?.page(at: index)?.string ?? ""
                return content.localizedStandardContains(term) || notes[index]?.localizedStandardContains(term) == true ||
                    titles[index]?.localizedStandardContains(term) == true || marked.contains(index)
            }
            if hit { found.append(index) }
            // Let visible text rows and newer queries run between short batches.
            if index % 4 == 3 { await Task.yield() }
        }
        return found
    }
}

private struct PageSummary: View {
    let source: NavigatorTextReader
    let snapshot: URL?
    let bytes: Data?
    let index: Int
    @State private var value = ""
    var body: some View {
        Text(value).foregroundStyle(.secondary).lineLimit(1)
            .task(id: index) {
                let text = await source.summary(index, snapshot: snapshot, bytes: bytes)
                if !Task.isCancelled { value = text }
            }
    }
}

private struct ReaderThumbnail: View {
    let block: BoardBlock
    let index: Int
    @State private var image: UIImage?
    @State private var failed = false
    private var current: Bool { index == block.page }
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Color.white
                if let image { Image(uiImage: image).resizable().scaledToFit() }
                else if failed { Image(systemName: "doc.badge.ellipsis").foregroundStyle(.gray) }
                else { ProgressView().tint(.gray) }
            }
            .aspectRatio(0.74, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(current ? Color.accentColor : .secondary.opacity(0.22), lineWidth: current ? 3 : 1))
            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
            HStack(spacing: 5) {
                Text("第 \(index + 1) 页").monospacedDigit().lineLimit(1)
                if block.pageInk?[index] != nil { Image(systemName: "pencil.tip").accessibilityLabel("批注") }
                if block.bookmarks?.contains(index) == true { Image(systemName: "bookmark.fill").accessibilityLabel("书签") }
            }.font(.subheadline).foregroundStyle(current ? Color.accentColor : Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
        .task(id: index) {
            guard image == nil else { return }
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            var leaf = block
            leaf.page = index
            leaf.mode = "single"
            let result = await DocumentRasterizer.shared.image(leaf, preferredEdge: 320)
            guard !Task.isCancelled else { return }
            failed = result == nil
            image = result
        }
        .onDisappear { image = nil }
    }
}

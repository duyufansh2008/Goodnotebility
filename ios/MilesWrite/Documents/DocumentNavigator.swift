import Combine
import PDFKit
import SwiftUI

struct DocumentNavigator: View {
    @Binding var block: BoardBlock
    let book: Notebook?
    let count: Int
    let chapters: [String]
    let snapshot: URL?
    let jump: (Int, CGRect?) -> Void
    @State private var markedBounds = [Int: CGRect]()
    @AppStorage("readerThumbnails") private var thumbnails = true
    @State private var readerText = NavigatorTextReader()
    @Environment(\.dismiss) private var dismiss
    @State private var filter = 0
    @State private var query = ""
    @State private var hits: [Int]?
    @State private var searching = false

    private var indices: [Int] {
        let pages = hits ?? Array(0..<count)
        if filter == 1 { return pages.filter { block.bookmarks?.contains($0) == true } }
        if filter == 2 { return pages.filter { block.notes[$0] != nil || block.markupInk?[$0] != nil } }
        if filter == 3 { return pages.filter { block.chapterNames?[$0] != nil } }
        return pages
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("目录", selection: $filter) {
                    Text("页码", tableName: "Documents").tag(0)
                    Text("书签").tag(1)
                    Text("批注").tag(2)
                    if block.chapterNames?.isEmpty == false { Text("章节", tableName: "Documents").tag(3) }
                }.pickerStyle(.segmented).padding(.horizontal)
                if searching { ProgressView() }
                if indices.isEmpty && !searching {
                    ContentUnavailableView("没有符合条件的页面", systemImage: "doc.text.magnifyingglass")
                } else {
                    ScrollViewReader { proxy in
                        Group {
                            if block.kind == .pdf && thumbnails {
                                ScrollView {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 210), spacing: 16)],
                                              spacing: 20) {
                                        ForEach(indices, id: \.self) { index in
                                            Button { select(index) } label: {
                                                ReaderThumbnail(block: block, index: index)
                                            }.buttonStyle(.plain).id(index)
                                            .accessibilityIdentifier("reader-thumbnail-\(index + 1)")
                                        }
                                    }.padding()
                                }.background(Color(uiColor: .systemGroupedBackground))
                            } else {
                                List(indices, id: \.self) { index in
                                    Button { select(index) } label: { row(index) }.id(index)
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
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .searchable(text: $query, prompt: "搜索")
            .task(id: query) { await search() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                // Drop only this navigator's derived state, not its onscreen PDFView or thumbnails.
                Task { await readerText.trim() }
            }
        }
    }

    private func select(_ index: Int) {
        jump(index, markedBounds[index])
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
            if markedBounds[index] != nil { Image(systemName: "pencil.tip").accessibilityLabel("手写批注") }
            if block.page == index { Image(systemName: "checkmark") }
        }
    }

    private func search() async {
        let term = query.tutorTrim
        markedBounds = [:]
        guard !term.isEmpty else { hits = nil; searching = false; return }
        searching = true
        do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
        let source = block
        var marked = Set<Int>()
        if InkOptions.enabled, let book {
            let rows = try? await BoardSearchIndex.shared.search(book, query: BoardSearchIndex.fold(term), recognize: true,
                                                                limit: 2000, cachedOnly: true, source: .annotation, block: source.id)
            guard !Task.isCancelled else { return }
            for hit in rows ?? [] {
                guard let page = hit.page, let bounds = hit.bounds else { continue }
                if marked.insert(page).inserted { markedBounds[page] = bounds }
            }
        }
        let results = await readerText.matches(term, count: count, pdf: source.kind == .pdf,
                                               snapshot: snapshot, bytes: source.data, chapters: chapters,
                                               notes: source.notes, titles: source.chapterNames ?? [:], marked: marked)
        if !Task.isCancelled { hits = results; searching = false }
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

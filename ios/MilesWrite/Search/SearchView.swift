import SwiftUI
import Combine

// Categories are existing shelf labels, selected by the student, never inferred from note content.
enum BoardSearchScope: Hashable {
    case all, current, page, category(String)

    func includes(_ book: Notebook, currentID: UUID?) -> Bool {
        guard !book.archived else { return false }
        switch self {
        case .all: return true
        case .current, .page: return book.id == currentID
        case .category(let name): return book.category == name
        }
    }
}

/// A limitation on the current result set, not a claim that recognition is running.
enum SearchRecognitionCoverage: Equatable {
    case handwritingOff, imagesOff, imageModelUnavailable, imageModelPaused, imageModelFailed, pending, paused

    static func includesRecognition(_ source: BoardSearchIndex.Source, handwriting: Bool, images: Bool) -> Bool {
        switch source {
        case .all: return handwriting || images
        case .ink, .annotation: return handwriting
        case .image: return images
        case .body, .formula, .voice: return false
        }
    }

    static func excludesHandwriting(_ source: BoardSearchIndex.Source, handwriting: Bool) -> Bool {
        !handwriting && (source == .all || source == .annotation)
    }

    static func notice(source: BoardSearchIndex.Source, handwriting: Bool, images: Bool,
                       imageModelReady: Bool, imageModelFailed: Bool, partialImageCache: Bool, missingIndex: Bool,
                       paused: Bool) -> Self? {
        if source == .ink && !handwriting { return .handwritingOff }
        if source == .image && !images { return .imagesOff }
        guard includesRecognition(source, handwriting: handwriting, images: images) else { return nil }
        let searchesImages = images && (source == .image || source == .all)
        guard missingIndex || (partialImageCache && searchesImages) else { return nil }
        if searchesImages && !imageModelReady {
            if imageModelFailed { return .imageModelFailed }
            return paused ? .imageModelPaused : .imageModelUnavailable
        }
        return paused ? .paused : .pending
    }

    var message: String {
        switch self {
        case .handwritingOff: return searchText("手写识别未开启，未查找手写笔迹。")
        case .imagesOff: return searchText("图片识别未开启，未查找图片和扫描页中的文字。")
        case .imageModelUnavailable: return searchText("图片识别尚未就绪，目前只能查找已识别的图片文字。")
        case .imageModelPaused: return searchText("图片识别已暂停，目前只能查找已识别的图片文字。")
        case .imageModelFailed: return searchText("图片识别暂时不可用，可到搜索设置查看原因。")
        case .pending: return searchText("部分资料尚未识别，当前只显示已有结果。")
        case .paused: return searchText("识别已暂停，目前只显示已有结果。")
        }
    }

    var initialMessage: String {
        switch self {
        case .handwritingOff: return searchText("手写识别未开启，搜索不含手写笔迹。")
        case .imagesOff: return searchText("图片识别未开启，搜索不含图片和扫描页中的文字。")
        default: return message
        }
    }

    var offersSettings: Bool {
        switch self {
        case .handwritingOff, .imagesOff, .imageModelUnavailable, .imageModelFailed: return true
        case .pending, .paused, .imageModelPaused: return false
        }
    }
}

/// Results and coverage snapshots only describe the request which produced them.
enum SearchRequestPresentation<Identity: Equatable> {
    case none, searching(Identity), settled(Identity)

    func owns(_ request: Identity) -> Bool {
        switch self {
        case .none: return false
        case .searching(let key), .settled(let key): return key == request
        }
    }

    func didFinish(_ request: Identity) -> Bool {
        if case .settled(let key) = self { return key == request }
        return false
    }

    func canReportNoMatches(for request: Identity, limitedCoverage: Bool) -> Bool {
        didFinish(request) && !limitedCoverage
    }
}

struct SearchResume {
    let query: String
    let area: BoardSearchScope
    let source: BoardSearchIndex.Source
    let current: UUID?
    let documentID: String?
    let documentPage: Int?
    let resultBook: UUID
    let resultDirectory: URL
    let resultBlock: String?
    let resultPage: Int?
    let resultPoint: CGPoint
    var resultFormula: GraphFormulaLocation?
    var resultCue: RecordingLocation?
    let resultScanFragment: SearchScanFragment?
    private var scanSelectionWasUnique = false

    static func route(_ row: SearchHit, bounds: CGRect?, query: String, area: BoardSearchScope,
                      source: BoardSearchIndex.Source, current: UUID?, document: String?, page: Int?,
                      books: [Notebook], openingResults: [SearchHit] = [],
                      finishedOpeningSearch: Bool = false) -> (Destination, SearchResume)? {
        guard books.contains(where: { $0.id == row.book.id && $0.directory == row.book.directory &&
                                      area.includes($0, currentID: current) }) else { return nil }
        let point = row.block == nil ? (bounds.map { CGPoint(x: $0.midX, y: $0.midY) } ?? row.point) : row.point
        let target = Destination(point: point, block: row.block, page: row.page,
            bounds: bounds, pageCoordinates: row.block != nil && row.bounds != nil,
            recording: row.recording, graphFormula: row.graphFormula)
        var resume = SearchResume(query: query, area: area, source: source, current: current,
            documentID: document, documentPage: page, resultBook: row.book.id, resultDirectory: row.book.directory,
            resultBlock: row.block, resultPage: row.page, resultPoint: row.point, resultFormula: row.graphFormula,
            resultCue: row.recording, resultScanFragment: row.scanFragment)
        if row.scanFragment != nil, finishedOpeningSearch {
            resume.scanSelectionWasUnique = resume.uniqueScanRow(in: openingResults)?.id == row.id
        }
        return (target, resume)
    }

    func matches(_ hit: SearchHit) -> Bool {
        guard resultScanFragment != .unverifiable, !hit.book.archived,
              hit.book.id == resultBook, hit.book.directory == resultDirectory,
              hit.block == resultBlock, hit.page == resultPage, hit.scanFragment == resultScanFragment,
              hit.graphFormula == resultFormula, hit.recording == resultCue else { return false }
        // A moved graph is still the same evidence; two layers or cues at its centre are not.
        return resultFormula != nil || resultCue != nil || hit.point == resultPoint
    }

    func matchesRequest(query: String, area: BoardSearchScope, source: BoardSearchIndex.Source,
                        directory: URL?) -> Bool {
        query == self.query && area == self.area && source == self.source && directory == resultDirectory
    }

    func restorationRow(in hits: [SearchHit], finished: Bool, complete: Bool) -> SearchHit? {
        guard resultScanFragment != nil else { return hits.first(where: matches) }
        guard scanSelectionWasUnique, finished, complete else { return nil }
        return uniqueScanRow(in: hits)
    }

    private func uniqueScanRow(in hits: [SearchHit]) -> SearchHit? {
        // A clipped list cannot establish uniqueness without another search.
        guard hits.count < BoardSearchIndex.resultLimit else { return nil }
        var found: SearchHit?
        for hit in hits where matches(hit) {
            guard found == nil else { return nil }
            found = hit
        }
        return found
    }
}

struct BoardSearch: View {
    let books: [Notebook]
    var current: Notebook?
    var document: BoardBlock?
    @State private var area = BoardSearchScope.all
    @State private var source = BoardSearchIndex.Source.all
    @State private var missingInk = [Notebook]()
    @State private var partialImageCache = false
    private var pendingInk: Bool { !missingInk.isEmpty }
    @AppStorage("imageOCR") private var images = false
    @AppStorage("inkEngine") private var engine = "pencil"
    let navigate: (Notebook, Destination, SearchResume) -> Void
    var ask: (() -> Void)? = nil
    var initialQuery: String = ""
    var resume: SearchResume?
    var initialArea: BoardSearchScope = .all
    @State private var appliedOpeningArea = false
    @State private var searchPresented = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var settingsOpen = false
    @State private var restoredResult = false
    private var scopeBook: UUID? { if let resume { return resume.current }; return current?.id }
    private var scopeDocument: String? {
        if let resume { return resume.documentID }
        return document?.supportsMarkup == true ? document?.id : nil
    }
    private var scopePage: Int? { if let resume { return resume.documentPage }; return document?.page }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("semanticSearch") private var semantic = false
    @AppStorage("localOCR") private var recognize = false
    @ObservedObject private var documents = DocumentOCR.shared
    @ObservedObject private var scheduler = LocalWorkScheduler.shared
    @AppStorage("lowPower") private var lowPower = false
    @State private var confirmRemoval = false
    @State private var engineError: String?
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var progress = ""
    @State private var incomplete = false
    @State private var presentation: SearchRequestPresentation<Request> = .none
    @State private var opening: UUID?
    @State private var revision = 0

    struct Request: Equatable {
        let directory: URL?
        let text: String
        var searchTerm: String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(96)) }
        let semantic: Bool
        let recognize: Bool
        let active: Bool
        let paused: Bool
        let revision: Int
        let ready: Bool
        let area: BoardSearchScope
        let source: BoardSearchIndex.Source
        let images: Bool

        func indexRevision(after id: UUID, books: [Notebook], scopeBook: UUID?) -> Int? {
            guard !text.isEmpty, let directory,
                  books.contains(where: { $0.id == id && $0.directory == directory &&
                                          area.includes($0, currentID: scopeBook) }) else { return nil }
            return revision + 1
        }
    }
    private var request: Request {
        Request(directory: current?.directory ?? books.first?.directory, text: query, semantic: semantic, recognize: recognize, active: phase == .active,
                paused: scheduler.systemRestricted || lowPower || scheduler.busy, revision: revision, ready: (recognize || images) && documents.ready,
                area: area, source: source, images: images)
    }
    private var enabled: Bool { (recognize || images) && !scheduler.systemRestricted && !lowPower }

    private var categories: [String] {
        Set(books.compactMap { $0.archived ? nil : $0.category }).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private struct ScrollResults: Equatable {
        let ids: [UUID]
        let finished: Bool
    }

    var body: some View {
        let choices = categories
        let key = request
        let searchTerm = key.searchTerm
        let hasQuery = !searchTerm.isEmpty
        let showsCurrent = hasQuery && key.active && presentation.owns(key)
        let visibleHits = showsCurrent ? hits : []
        let hasReadError = showsCurrent && incomplete
        let searchProgress = hasQuery && key.active ? (showsCurrent ? progress : searchText("正在搜索")) : ""
        let excludesImages = key.source == .all && !key.images
        let excludesInk = SearchRecognitionCoverage.excludesHandwriting(key.source, handwriting: key.recognize)
        let coverage = SearchRecognitionCoverage.notice(source: key.source, handwriting: key.recognize, images: key.images,
            imageModelReady: documents.ready, imageModelFailed: documents.error != nil,
            partialImageCache: showsCurrent && partialImageCache, missingIndex: showsCurrent && pendingInk, paused: key.paused)
        NavigationStack {
            ScrollViewReader { scroll in
            List {
                filters(choices)
                    .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
                if !hasQuery, coverage == nil {
                    searchHint(excludesInk: excludesInk, excludesImages: excludesImages)
                } else if excludesInk || excludesImages || coverage != nil {
                    recognitionNotice(coverage, hasQuery: hasQuery, excludesInk: excludesInk, excludesImages: excludesImages)
                }
                if !hasQuery { actions }
                if !searchProgress.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(searchProgress).font(.subheadline).lineLimit(2)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !visibleHits.isEmpty {
                    Section {
                        ForEach(visibleHits) { row in
                            SearchResultRow(row: row, term: searchTerm, opening: row.id == opening) {
                                opening = row.id
                            }.id(row.id)
                        }
                    } header: {
                        Text(visibleHits.count >= BoardSearchIndex.resultLimit ? searchText("仅显示前 100 条结果") : searchText("找到 %d 条", visibleHits.count))
                            .accessibilityIdentifier(presentation.didFinish(key) && !hasReadError
                                ? "search-results-count" : "search-results-partial")
                    }
                } else if showsCurrent && presentation.didFinish(key) && !hasReadError {
                    if presentation.canReportNoMatches(for: key, limitedCoverage: coverage != nil) {
                        if excludesInk || excludesImages || area != .all || source != .all {
                            Label(searchText("当前搜索范围内没有匹配结果"), systemImage: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            if excludesInk { Button("启用手写搜索") { recognize = true } }
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                    if area != .all || source != .all {
                        Button("改查整个书架") { area = .all; source = .all }
                    }
                }
                if hasReadError {
                    Button("部分资料未能读取，重新搜索") { revision += 1 }
                }
                if hasQuery { actions }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("搜索画板")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !appliedOpeningArea {
                    appliedOpeningArea = true
                    if initialArea == .current, resume == nil { area = .current }
                    // A fresh search starts at the keyboard. Restored results and
                    // VoiceOver keep their own reading position and focus.
                    if !voiceOver, resume == nil, initialQuery.isEmpty { searchPresented = true }
                }
                guard query.isEmpty else { return }
                query = resume?.query ?? initialQuery
                if let resume {
                    switch resume.area {
                    case .all: area = .all
                    case .category(let name):
                        if choices.contains(name) { area = resume.area } else { query = ""; area = .all }
                    case .current, .page:
                        if books.contains(where: { $0.id == resume.current && !$0.archived }),
                           resume.area != .page || resume.documentID != nil { area = resume.area }
                        else { query = ""; area = .all }
                    }
                    source = resume.source
                }
            }
            .onChange(of: ScrollResults(ids: hits.map(\.id), finished: presentation.didFinish(key))) { _, result in
                restoreScroll(for: key, finished: result.finished, using: scroll)
            }
            .onChange(of: choices) { _, available in
                if case .category(let name) = area, !available.contains(name) {
                    // Never broaden an in-flight private query after its label disappears.
                    query = ""
                    area = .all
                }
            }
            .onChange(of: books) { _, _ in
                revision += 1
            }
            .boardSearchBar(text: $query, presented: $searchPresented)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("搜索设置", systemImage: "line.3.horizontal.decrease.circle") { settingsOpen = true }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(isPresented: $settingsOpen) {
                NavigationStack {
                    Form { controls }
                        .navigationTitle("搜索设置")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { settingsOpen = false }
                                    .accessibilityIdentifier("search-settings-done")
                            }
                        }
                }
            }
            .task(id: opening) {
                let key = request
                guard key.active, presentation.owns(key),
                      let opening, let row = hits.first(where: { $0.id == opening }) else { return }
                var bounds = row.bounds
                if #available(iOS 27.0, *), !key.paused, row.relevance == nil, bounds != nil {
                    bounds = await BoardSearchIndex.refine(row, query: query) ?? bounds
                }
                guard !Task.isCancelled, self.opening == opening, key == request else { return }
                guard let (target, resume) = SearchResume.route(row, bounds: bounds, query: query, area: area,
                    source: source, current: scopeBook, document: scopeDocument, page: scopePage, books: books,
                    openingResults: hits, finishedOpeningSearch: presentation.didFinish(key) && !incomplete) else { return }
                navigate(row.book, target, resume)
                dismiss()
            }
            .onReceive(NotificationCenter.default.publisher(for: .inkIndexReady).receive(on: RunLoop.main)) { notice in
                if let id = notice.object as? UUID,
                   let updated = request.indexRevision(after: id, books: books, scopeBook: scopeBook) {
                    revision = updated
                }
            }
            .task(id: request) { await run(request) }
            .task(id: missingInk, priority: .utility) {
                let key = request
                guard !missingInk.isEmpty, key.active, !key.paused, presentation.owns(key) else { return }
                do { try await Task.sleep(for: .seconds(InkOptions.interval)) } catch { return }
                for book in missingInk {
                    guard !Task.isCancelled, key == request else { return }
                    await BoardSearchIndex.shared.warm(book)
                }
            }
            }
        }
    }

    private var scopeTitle: String {
        switch area {
        case .all: String(localized: "所有画板")
        case .current: scopeBook == current?.id ? String(localized: "当前画板") : String(localized: "搜索开始时的画板")
        case .page: scopePage.map { searchText("第 %d 页", $0 + 1) } ?? String(localized: "指定文档页")
        case .category(let name): name
        }
    }

    private func filters(_ choices: [String]) -> some View {
        let location = Menu {
            Picker("范围", selection: $area) {
                Text("所有画板").tag(BoardSearchScope.all)
                if let scopeBook, books.contains(where: { $0.id == scopeBook && !$0.archived }) {
                    Text(LocalizedStringKey(scopeBook == current?.id ? "当前画板" : "搜索开始时的画板")).tag(BoardSearchScope.current)
                    if scopeDocument != nil { Text("指定文档页").tag(BoardSearchScope.page) }
                }
                if !choices.isEmpty {
                    Section("画板分类") {
                        ForEach(choices, id: \.self) { name in
                            Text(verbatim: name).tag(BoardSearchScope.category(name))
                        }
                    }
                }
            }
            .pickerStyle(.inline)
        } label: {
            if case .category = area {
                filterLabel("画板分类", value: Text(verbatim: scopeTitle))
            } else {
                filterLabel("范围", value: Text(verbatim: scopeTitle))
            }
        }.accessibilityIdentifier("search-area")
        let origin = Menu {
            Picker("来源", selection: $source) {
                ForEach(BoardSearchIndex.Source.allCases, id: \.self) { item in
                    Text(LocalizedStringKey(item.rawValue)).tag(item)
                }
            }
            .pickerStyle(.inline)
        } label: {
            filterLabel("来源", value: Text(LocalizedStringKey(source.rawValue)))
        }.accessibilityIdentifier("search-source")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                location.fixedSize()
                Spacer(minLength: 4)
                origin.fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                location
                origin
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
    }

    private func filterLabel(_ title: LocalizedStringKey, value: Text) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            value.fontWeight(.medium)
            Image(systemName: "chevron.down").font(.caption.bold()).accessibilityHidden(true)
        }
        .font(.subheadline)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func searchHint(excludesInk: Bool, excludesImages: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                switch area {
                case .all: Text("搜索所有未归档画板")
                case .current, .page:
                    if let book = books.first(where: { area.includes($0, currentID: scopeBook) }) {
                        Text(verbatim: book.name)
                    } else {
                        Text(verbatim: scopeTitle)
                    }
                case .category: Text("仅搜索此分类中的画板", tableName: "Search")
                }
            }
            .font(.headline)
            Group {
                if excludesInk && excludesImages {
                    Text("搜索不含手写笔迹和图片、扫描页中的文字。", tableName: "Search")
                } else if excludesInk {
                    Text(verbatim: SearchRecognitionCoverage.handwritingOff.initialMessage)
                } else if excludesImages {
                    Text(verbatim: SearchRecognitionCoverage.imagesOff.initialMessage)
                } else if source == .all {
                    Text("试试搜课程名称或「机会成本」，查找笔记或讲义。")
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("search-empty-scope")
    }

    private func recognitionNotice(_ coverage: SearchRecognitionCoverage?, hasQuery: Bool, excludesInk: Bool,
                                   excludesImages: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Group {
                    if excludesInk {
                        Text(verbatim: SearchRecognitionCoverage.handwritingOff.message)
                            .accessibilityIdentifier("search-handwriting-scope")
                    }
                    if excludesImages {
                        Text(verbatim: SearchRecognitionCoverage.imagesOff.message)
                            .accessibilityIdentifier("search-image-scope")
                    }
                    if let coverage {
                        Text(verbatim: hasQuery ? coverage.message : coverage.initialMessage)
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if coverage?.offersSettings == true {
                    Button { settingsOpen = true } label: {
                        Text("查看识别设置", tableName: "Search")
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if let ask {
            Button {
                dismiss()
                ask()
            } label: {
                Label(searchText("询问画布助教"), systemImage: "sparkles")
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
        }
    }

    private var controls: some View {
        Section {
            Toggle(isOn: $semantic) {
                Label("本机语义搜索", systemImage: "text.magnifyingglass")
            }
            .onChange(of: semantic) { _, enabled in
                if !enabled { Task { await BoardSearchIndex.shared.clearRelated() } }
            }
            if semantic {
                Text("精确结果优先。相关内容只在本机匹配，系统缺少对应语言模型时使用关键词。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle(isOn: $recognize) {
                Label("手写搜索", systemImage: "text.viewfinder")
            }
            .accessibilityIdentifier("search-local-handwriting")
            Toggle("识别图片与扫描件", isOn: $images)
                .accessibilityIdentifier("search-local-images")
            if recognize || images {
                DocumentOCRStatus()
                Button(searchText("清除已下载的模型与识别缓存"), role: .destructive) {
                    confirmRemoval = true
                }
                .confirmationDialog(searchText("删除识别文件？"), isPresented: $confirmRemoval, titleVisibility: .visible) {
                    Button(searchText("清除已下载的模型与识别缓存"), role: .destructive) {
                        recognize = false
                        images = false
                        if ["small", "medium"].contains(engine) { engine = "pencil" }
                        Task {
                            do { try await BoardSearchIndex.shared.removeModels() }
                            catch { engineError = error.localizedDescription }
                        }
                    }
                }
            }
        } footer: {
            if !recognize && !images {
                Text(settingText("关闭后仍可查找画板名称、文字和文档内容。"))
                if let issue = documents.error { Text(issue) }
            } else if scheduler.busy {
                Text("录音转写或内存紧张时暂停识别。仍可搜索已有文字。")
            } else if !enabled {
                Text("低电量、省电模式或设备过热时暂停识别。仍可搜索画板中的文字。")
            } else {
                Text("默认由系统识别手写。图片与扫描件需另行下载 PaddleOCR。")
            }
            if let engineError { Text(engineError) }
        }
    }

    @MainActor
    private func restoreScroll(for key: Request, finished: Bool, using scroll: ScrollViewProxy) {
        guard key == request, key.active, presentation.owns(key), !restoredResult, let resume,
              resume.matchesRequest(query: key.text, area: key.area, source: key.source,
                                    directory: key.directory) else { return }
        if let row = resume.restorationRow(in: hits, finished: finished, complete: !incomplete) {
            restoredResult = true
            scroll.scrollTo(row.id, anchor: .center)
        } else if finished && resume.resultScanFragment != nil {
            // No exact place to restore in this request. Leave the list alone.
            restoredResult = true
        }
    }

    @MainActor
    private func run(_ key: Request) async {
        guard !Task.isCancelled, key == request else { return }
        opening = nil
        hits.removeAll()
        incomplete = false
        missingInk = []
        partialImageCache = false
        engineError = nil
        progress = ""
        let text = key.searchTerm
        guard !text.isEmpty, key.active else { presentation = .none; return }
        presentation = .searching(key)
        progress = searchText("正在搜索")
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        var active = books.filter { key.area.includes($0, currentID: scopeBook) }
        if let i = active.firstIndex(where: { $0.id == current?.id }) { active.swapAt(0, i) }
        let term = BoardSearchIndex.fold(text)
        // An explicit handwriting/image search must not schedule the other source's index.
        let includeRecognition = SearchRecognitionCoverage.includesRecognition(key.source, handwriting: key.recognize, images: key.images)
        let modes = includeRecognition ? [false, true] : [false]
        let worker = BoardSearchIndex.shared
        var direct = [SearchHit](), recognized = [SearchHit]()
        var missing = [Notebook]()
        func publish(_ rows: [SearchHit], ink: Bool) {
            let maxCount = BoardSearchIndex.resultLimit
            if ink { recognized = SearchHit.ranked(recognized, adding: rows, limit: maxCount) }
            else { direct = SearchHit.ranked(direct, adding: rows, limit: maxCount) }
            // Reserve places for both sources even if a single PDF fills the list.
            let first = max(maxCount / 2, maxCount - recognized.count)
            let front = Array(direct.prefix(first)) + recognized + Array(direct.dropFirst(first))
            hits = SearchHit.ranked([], adding: front, limit: maxCount)
        }
        for cached in [true, false] {
            let queue = cached ? active : missing
            for (index, book) in queue.enumerated() {
                for ink in (cached ? modes : [false]) {
                    guard !Task.isCancelled, key == request else { return }
                    if ink && [.body, .voice, .formula].contains(key.source) { continue }
                    if !ink && [.ink, .image].contains(key.source) { continue }
                    do {
                        if cached {
                            let coverage = try await worker.cacheCoverage(book, ink: ink)
                            guard !Task.isCancelled, key == request else { return }
                            if coverage == .missing {
                                if ink { missingInk.append(book) } else { missing.append(book) }
                                continue
                            }
                            if coverage == .handwritingOnly && (key.source == .all || key.source == .image) {
                                partialImageCache = true
                                // Keep existing handwriting hits. Model preparation and cache upgrades
                                // remain owned by the normal background indexer, not a search query.
                                if key.source == .image { continue }
                            }
                        }
                        if !cached { progress = "\(searchText("正在搜索")) · \(index + 1)/\(queue.count)  \(book.name)" }
                        let rows = try await worker.search(book, query: term, recognize: ink, limit: BoardSearchIndex.resultLimit,
                                                           includeGraphFormulas: true, cachedOnly: cached, source: key.source, block: key.area == .page ? scopeDocument : nil,
                                                           page: key.area == .page ? scopePage : nil)
                        guard !Task.isCancelled && key == request else { return }
                        if !rows.isEmpty { publish(rows, ink: ink) }
                    } catch {
                        guard !Task.isCancelled, key == request else { return }
                        incomplete = true
                    }
                }
            }
        }
        if key.semantic && key.source == .all && key.area != .page && !key.paused && text.count >= 2 && hits.count < BoardSearchIndex.resultLimit {
            progress = String(localized: "正在查找相关内容")
            for ink in modes {
                for book in active {
                    guard !Task.isCancelled, key == request else { return }
                    guard let rows = try? await worker.related(book, query: text, ink: ink, includeGraphFormulas: true) else { continue }
                    guard !Task.isCancelled, key == request else { return }
                    let novel = rows.filter { row in
                        !hits.contains {
                            $0.book.id == row.book.id && $0.block == row.block && $0.page == row.page &&
                                $0.snippet == row.snippet && $0.point == row.point &&
                                $0.graphFormula == row.graphFormula && $0.recording == row.recording
                        }
                    }
                    hits = SearchHit.ranked(hits, adding: novel, limit: BoardSearchIndex.resultLimit)
                }
            }
        }
        if !Task.isCancelled, key == request {
            progress = ""
            presentation = .settled(key)
        }
    }
}

private extension View {
    @ViewBuilder
    func boardSearchBar(text: Binding<String>, presented: Binding<Bool>) -> some View {
        if #available(iOS 17.1, *) {
            searchable(text: text, isPresented: presented,
                       placement: .navigationBarDrawer(displayMode: .always), prompt: "输入关键词")
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            // iOS 17.0 can hide Done and Settings during search. Keep manual focus there.
            searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: "输入关键词")
        }
    }
}

private struct SearchResultRow: View {
    let row: SearchHit
    let term: String
    let opening: Bool
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    if row.snippet != row.book.name {
                        Text(verbatim: row.book.name).font(.subheadline.weight(.semibold))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    }
                    excerpt.font(.body).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { details }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) { details }
                    }.font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if opening {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.forward").font(.caption.bold())
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // Highlight only an actual range in the displayed excerpt. Normalized matches
    // can span removed whitespace or changed characters; never guess an offset.
    private var excerpt: Text {
        guard row.relevance == nil, !row.approximate else { return Text(verbatim: row.snippet) }
        var text = AttributedString(row.snippet)
        if let match = text.range(of: term, options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) {
            text[match].backgroundColor = Color.yellow.opacity(0.35)
            text[match].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(text)
    }

    @ViewBuilder private var details: some View {
        if row.relevance != nil { Text("相关").fontWeight(.semibold) }
        else if row.approximate { Text(searchText("近似")).fontWeight(.semibold) }
        Text(row.graphFormula == nil ? row.label : String(localized: "图形公式"))
        if let cue = row.recording {
            Label(Recording.clock(cue.time), systemImage: "waveform").monospacedDigit()
        } else if let page = row.page {
            Text(searchText("第 %d 页", page + 1))
        }
    }
}

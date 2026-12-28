import SwiftUI
import UIKit
import PencilKit
import PDFKit
import UniformTypeIdentifiers

// A reference is stable within this account session (openWindow reuses it).
// Its restored value has no path, title, account identifier, or authority to
// reopen a file after a process restart.
struct NotebookReferenceRoute: Codable, Hashable {
    static let group = "notebook-reference"
    private static let launch = UUID().uuidString
    let notebook: UUID
    private let scope: String

    @MainActor
    init(_ id: UUID, library: Library, account: CloudAccount) {
        notebook = id
        scope = Self.key(library, account)
    }

    @MainActor
    private static func key(_ library: Library, _ account: CloudAccount) -> String {
        Library.key("\(launch):\(library.workspace):\(account.generation)")
    }

    @MainActor
    func resolve(in library: Library, account: CloudAccount) -> Notebook? {
        guard library.workspaceIsReadable, !account.workspaceLocked, scope == Self.key(library, account) else { return nil }
        return library.books.first { !$0.archived && $0.id == notebook }
    }
}

/// A single writer always opens and validates disk normally. A secondary *reader*
/// can borrow that exact saved version without constructing another PDF/ink working
/// set. No UIView, PKCanvasView, PDFDocument, mutable editor, or undo state is shared.
@MainActor
final class NotebookWindowWorkset {
    static let shared = NotebookWindowWorkset()

    struct Key: Equatable {
        let route: NotebookReferenceRoute
        let url: URL
        let files: BoardStore.JournalFiles
    }

    final class Plan {
        enum Contents { case pages(NoteRenderer), whiteboard(UIImage) }
        let key: Key
        let contents: Contents
        init(_ key: Key, _ contents: Contents) { self.key = key; self.contents = contents }
    }

    typealias Loaded = (board: Board?, whiteboard: UIImage?)
    /// Each active revision decodes independently; leases share only an exact key.
    @MainActor
    final class Read {
        let key: Key
        let task: Task<Loaded, Error>
        fileprivate var users = Set<UUID>()

        init(key: Key, operation: @escaping @Sendable () throws -> Loaded) {
            self.key = key
            task = Task.detached(priority: .utility, operation: operation)
        }

        fileprivate func invalidate() {
            users.removeAll()
            task.cancel()
        }
    }

    struct Lease: Sendable {
        let read: Read
        fileprivate let id: UUID
    }

    // Bounded by live consumer leases, not by the number of books or revisions
    // ever opened. No completed result is cached after its final lease leaves.
    private var activeReads: [Read] = []

    func isCurrent(_ lease: Lease) -> Bool { lease.read.users.contains(lease.id) }

    func acquire(_ key: Key, operation: @escaping @Sendable () throws -> Loaded) -> Lease {
        let read: Read
        if let existing = activeReads.first(where: { $0.key == key }) {
            read = existing
        } else {
            read = Read(key: key, operation: operation)
            activeReads.append(read)
        }
        let id = UUID()
        read.users.insert(id)
        return Lease(read: read, id: id)
    }

    func release(_ lease: Lease) {
        let read = lease.read
        guard read.users.remove(lease.id) != nil, read.users.isEmpty else { return }
        read.task.cancel()
        activeReads.removeAll { $0 === read }
    }

    // Only active reader views own render plans. The process does not retain an
    // unused grouped index or a rendered bitmap, regardless of notebook size.
    private(set) weak var lastPlan: Plan?
    private var seed: (key: Key, board: Board)?
    private(set) var epoch = UUID()

    func reset() {
        epoch = UUID()
        seed = nil
        lastPlan = nil
        for read in activeReads { read.invalidate() }
        activeReads.removeAll()
    }

    /// One small, immutable, copy-on-write seed. The serialized limit bounds
    /// inline content; external PDFs and decoded ink need separate limits.
    /// No hashing, serialization, image rendering or file I/O on editor restore.
    static func eligible(_ scene: Board, files: BoardStore.JournalFiles) -> Bool {
        guard files.fitsInlineBudget,
              scene.blocks.count <= 256, scene.inkGroups.count <= 2048,
              (scene.pages?.sheets.count ?? 0) <= 1024 else { return false }
        // Preserve app performance on busy/low-memory devices, and never
        // retain multiple over-budget versions through the editor offer path.
        var remaining = 32 * 1024 * 1024
        for block in scene.blocks {
            guard block.kind != .video, block.kind != .recording else { return false }
            if let bytes = block.data {
                guard bytes.count <= remaining else { return false }
                remaining -= bytes.count
            }
        }
        let strokes = scene.drawing.strokes
        guard strokes.count <= 2048 else { return false }
        var points = 65_536
        for stroke in strokes {
            guard stroke.path.count <= points else { return false }
            points -= stroke.path.count
        }
        return true
    }

    func prune(_ books: [Notebook]) {
        func allowed(_ key: Key) -> Bool {
            books.contains { $0.id == key.route.notebook && !$0.archived && $0.store.url == key.url }
        }
        if let key = seed?.key, !allowed(key) { seed = nil }
        if let key = lastPlan?.key, !allowed(key) { lastPlan = nil }
        activeReads.removeAll { read in
            guard !allowed(read.key) else { return false }
            read.invalidate()
            return true
        }
        // Each window also re-resolves its route after awaiting.
    }

    /// Capture this particular authorized session, not whichever account happens
    /// to be current if UIKit lays out an old controller after an account switch.
    static func editorPublisher(for book: Notebook, library: Library, account: CloudAccount)
        -> ((Board, BoardStore.JournalFiles) -> Void)? {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return nil }
        let route = NotebookReferenceRoute(book.id, library: library, account: account)
        let url = book.store.url
        return { [weak library, weak account] board, files in
            guard let library, let account, UIApplication.shared.isProtectedDataAvailable,
                  route.resolve(in: library, account: account)?.store.url == url else { return }
            shared.offer(board, key: Key(route: route, url: url, files: files))
        }
    }

    func dropSeed(at url: URL) {
        if seed?.key.url == url { seed = nil }
    }

    func offer(_ board: Board, key: Key) {
        // Drop the old editor's seed even when the next notebook is ineligible.
        seed = Self.eligible(board, files: key.files) ? (key, board) : nil
    }

    func saved(_ key: Key) -> Board? { seed?.key == key ? seed?.board : nil }
    func plan(_ key: Key) -> Plan? { lastPlan?.key == key ? lastPlan : nil }
    func remember(_ plan: Plan) { lastPlan = plan }
}

@MainActor
struct NotebookReferenceWindow: View {
    let route: NotebookReferenceRoute?
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var paragraphCopy = ReferenceParagraphCopy()

    var body: some View {
        NavigationStack {
            Group {
                if let route, let book = route.resolve(in: library, account: account) {
                    NotebookReferenceReader(book: book, route: route, phase: phase, paragraphCopy: paragraphCopy) {
                        route.resolve(in: library, account: account)?.store.url == book.store.url
                    }
                        .id(route)
                } else {
                    ContentUnavailableView("请从书架重新打开笔记对照", systemImage: "book.closed")
                }
            }
            .navigationTitle("笔记对照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { paragraphCopy.revoke(); dismiss() }
                }
            }
        }
        .background { ReferenceParagraphCopyAnchor(copy: paragraphCopy) }
        .onDisappear { paragraphCopy.revoke() }
        .privacySensitive()
    }
}

@MainActor
private struct NotebookReferenceReader: View {
    let book: Notebook
    let route: NotebookReferenceRoute
    let phase: ScenePhase
    let paragraphCopy: ReferenceParagraphCopy
    let authorized: @MainActor () -> Bool

    private struct LoadKey: Equatable { let active: Bool; let revision: Int }
    @State private var snapshot: NotebookWindowWorkset.Plan?
    private var contents: NotebookWindowWorkset.Plan.Contents? { snapshot?.contents }
    @State private var page = 0
    @State private var readingText = false
    @State private var image: UIImage?
    @State private var revision = 0
    @State private var failed = false
    @State private var paused = false
    @State private var protectedAvailable = UIApplication.shared.isProtectedDataAvailable

    var body: some View {
        Group {
            if phase != .active || !protectedAvailable {
                Image(systemName: "book.closed").accessibilityHidden(true)
            } else if failed || paused {
                ContentUnavailableView {
                    if paused { Label("为节省内存，对照已暂停", systemImage: "pause.circle") }
                    else { Label("暂时无法读取已保存的笔记", systemImage: "book.closed") }
                } actions: {
                    Button("重新载入") { refresh() }
                }
            } else if let image {
                VStack(spacing: 6) {
                    Text(verbatim: book.name).font(.headline).lineLimit(2)
                    if readingText, case .pages(let renderer) = contents {
                        ReferencePageReading(blocks: renderer.referenceBlocks(on: page), pages: renderer.pages, index: page,
                                             paragraphCopy: paragraphCopy, currentPage: copyablePage)
                            .id(page)
                    } else {
                        ReferenceZoomImage(image: image)
                            .accessibilityLabel(Text("只读快照"))
                    }
                    if case .pages(let renderer) = contents {
                        let count = renderer.pages.sheets.count
                        HStack {
                            Button { turn(page - 1) } label: { Label("上一页", systemImage: "chevron.backward") }
                                .disabled(page == 0)
                            Spacer()
                            PageNumberInput(count: count, current: page, label: "\(page + 1) / \(count)", pdf: false, turn: turn)
                            Spacer()
                            Button { turn(page + 1) } label: { Label("下一页", systemImage: "chevron.forward") }
                                .disabled(page + 1 >= count)
                        }
                        .padding(.horizontal)
                        Button {
                            paragraphCopy.revoke()
                            readingText.toggle()
                        } label: {
                            Group {
                                if readingText { Label("查看本页快照", systemImage: "photo") }
                                else { Label("阅读本页文字", systemImage: "text.alignleft") }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("reference-page-reading-mode")
                    } else {
                        Text("白板对照显示上次保存的视野").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            } else {
                ProgressView()
            }
        }
        .toolbar {
            if phase == .active, image != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { refresh() } label: { Label("重新载入", systemImage: "arrow.clockwise") }
                }
            }
        }
        .task(id: LoadKey(active: phase == .active && protectedAvailable && !paused, revision: revision)) {
            guard phase == .active, protectedAvailable, snapshot == nil, !failed, !paused else { return }
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            paragraphCopy.revoke()
            paused = true
            revision &+= 1
            NotebookWindowWorkset.shared.reset()
            snapshot = nil
            image = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            paragraphCopy.revoke()
            revision &+= 1
            snapshot = nil
            image = nil
            protectedAvailable = false
            NotebookWindowWorkset.shared.reset()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            protectedAvailable = true
            failed = false
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { paragraphCopy.revoke() }
            if phase == .background { revision &+= 1; snapshot = nil; image = nil; failed = false }
        }
    }

    private func copyablePage() -> Int? {
        guard phase == .active, protectedAvailable, UIApplication.shared.isProtectedDataAvailable,
              !paused, !failed, readingText, image != nil, case .some(.pages(_)) = contents, authorized() else { return nil }
        return page
    }

    private func refresh() {
        paragraphCopy.revoke()
        snapshot = nil
        image = nil
        failed = false
        paused = false
        revision += 1
    }

    private func turn(_ next: Int) {
        guard case .pages(let renderer) = contents, renderer.pages.sheets.indices.contains(next) else { return }
        paragraphCopy.revoke()
        image = renderer.referencePage(next)
        page = next
    }

    @MainActor
    private func load() async {
        let store = book.store
        let repository = NotebookWindowWorkset.shared
        let epoch = repository.epoch, request = revision
        func current() -> Bool {
            guard !Task.isCancelled, !paused, request == revision, authorized() else { return false }
            guard UIApplication.shared.isProtectedDataAvailable else { protectedAvailable = false; return false }
            // Another scene can purge process resources while this view is still
            // active. Restart once under the new epoch instead of leaving a spinner.
            guard repository.epoch == epoch else { revision &+= 1; return false }
            return true
        }
        func install(_ plan: NotebookWindowWorkset.Plan) {
            snapshot = plan
            switch plan.contents {
            case .pages(let renderer): turn(min(page, renderer.pages.sheets.count - 1))
            case .whiteboard(let preview): image = preview
            }
        }
        do {
            // A restored route is not authority. Validate again after *each* await.
            guard current() else { return }
            let files = try await Task.detached(priority: .utility) {
                try Self.savedFiles(store)
            }.value
            guard current() else { return }
            let key = NotebookWindowWorkset.Key(route: route, url: store.url, files: files)
            if let shared = repository.plan(key) { install(shared); return }
            // A seed is only ever used to draw a read-only reference, never to
            // restore, save, export or sync the primary editor.
            let seed = repository.saved(key)
            let lease = repository.acquire(key) {
                try Task.checkCancellation()
                var scene = try seed ?? store.load()
                try Task.checkCancellation()
                guard files == (try Self.savedFiles(store)) else { throw CocoaError(.fileReadUnknown) }
                if scene.pages == nil { return (nil, try BoardStore.thumbnail(scene)) }
                for i in scene.blocks.indices {
                    if scene.blocks[i].kind == .recording { scene.blocks[i].recording = nil }
                    if scene.blocks[i].kind == .video { scene.blocks[i].data = nil }
                }
                return (scene, nil)
            }
            defer { repository.release(lease) }
            let result = await withTaskCancellationHandler {
                await lease.read.task.result
            } onCancel: {
                Task { @MainActor in repository.release(lease) }
            }
            guard current() else { return }
            // The source can be archived and restored while a synchronous decoder
            // is finishing. A revoked lease cannot publish into its replacement.
            guard repository.isCurrent(lease) else { revision &+= 1; return }
            let (scene, whiteboard) = try result.get()
            // A peer may have completed this revision while we were on the disk path.
            if let shared = repository.plan(key) { install(shared); return }
            let plan: NotebookWindowWorkset.Plan
            if let scene, let pages = scene.pages, !pages.sheets.isEmpty {
                plan = .init(key, .pages(NoteRenderer(scene, pages: pages)))
            } else if let whiteboard {
                plan = .init(key, .whiteboard(whiteboard))
            } else { throw CocoaError(.fileReadCorruptFile) }
            repository.remember(plan)
            install(plan)
        } catch {
            if current() { failed = true }
        }
    }

    nonisolated private static func savedFiles(_ store: BoardStore) throws -> BoardStore.JournalFiles {
        // No writable paths or unsaved placeholders. Use the writer's identity
        // for *both* independently, atomically replaced files (not mtime alone).
        let values = try store.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
        let files = try store.journalFiles()
        guard files.base != nil else { throw CocoaError(.fileReadUnknown) }
        return files
    }
}

/// A transient, explicitly requested reading of this saved page. Never run OCR,
/// index a book or send its contents. PDF text follows the same extraction policy
/// as other local reading tools. Do not read neighbouring leaves in a PDF strip.
struct ReferencePageTranscript: Sendable {
    var passages: [String] = []
    var partial = false

    static func load(_ blocks: [BoardBlock], pages: NotePages, index: Int) throws -> Self {
        guard pages.sheets.indices.contains(index) else { return Self() }
        let paper = pages.frame(index)
        var result = Self(), remaining = 24_000, byteBudget = 24 * 1024 * 1024
        func append(_ source: String) {
            // Character count does not bound work: one grapheme can contain
            // thousands of combining scalars. Never copy/trim more than the
            // remaining byte budget, and never introduce a replacement scalar.
            let bytes = source.utf8
            var end = bytes.index(bytes.startIndex, offsetBy: remaining, limitedBy: bytes.endIndex) ?? bytes.endIndex
            if end != bytes.endIndex {
                result.partial = true
                while end > bytes.startIndex, bytes[end] & 0xC0 == 0x80 { bytes.formIndex(before: &end) }
            }
            let slice = bytes[..<end]
            remaining -= slice.count
            let piece = String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.passages.append(piece) }
        }
        for block in blocks {
            try Task.checkCancellation()
            guard pages.index(block.frame.midY) == index else { continue }
            // Legacy objects can cross the sheet edge; don't read an adjacent
            // sheet's text when only a clipped fragment is visible in this one.
            let renderedBounds = block.frame.applying(block.worldToPDF.inverted()).standardized
            guard paper.contains(renderedBounds) else { result.partial = true; continue }
            guard remaining > 0, result.passages.count < 64 else { result.partial = true; break }
            switch block.kind {
            case .text:
                append(block.text)
            case .pdf:
                guard let bytes = block.data, bytes.count <= byteBudget else { result.partial = true; continue }
                byteBudget -= bytes.count
                guard let pdf = try? Documents.extractionPDF(bytes) else { result.partial = true; continue }
                let leaves = PDFPageStrip(block).visible(in: block.frame)
                if leaves.isEmpty { result.partial = true }
                for leaf in leaves {
                    try Task.checkCancellation()
                    guard remaining > 0, result.passages.count < 64 else { result.partial = true; break }
                    guard block.frame.contains(leaf.rect), let page = pdf.page(at: leaf.index),
                          page.numberOfCharacters > 0, page.numberOfCharacters <= 96_000,
                          let text = page.selection(for: page.bounds(for: .cropBox))?.string,
                          !text.isEmpty else { result.partial = true; continue }
                    append(text)
                }
            default:
                result.partial = true
            }
        }
        return result
    }
}

// One reading view may copy only the displayed text of its current, in-memory page.
// No copy action can outlive a page change or transfer to another window.
@MainActor
final class ReferenceParagraphCopy {
    struct Ticket: Equatable {
        fileprivate let page: Int
        private let nonce = UUID()

        fileprivate init(page: Int) { self.page = page }
    }

    private var active: Ticket?
    private var passages: [String] = []
    fileprivate weak var anchor: UIView?

    fileprivate var windowIsActive: Bool {
        guard let window = anchor?.window, !window.isHidden else { return false }
        return window.windowScene?.activationState == .foregroundActive
    }

    func begin(page: Int) -> Ticket {
        let ticket = Ticket(page: page)
        active = ticket
        passages = []
        return ticket
    }

    @discardableResult
    func show(_ transcript: ReferencePageTranscript, for ticket: Ticket) -> Bool {
        guard ticket == active else { return false }
        passages = transcript.passages
        return true
    }

    func revoke(_ ticket: Ticket? = nil) {
        guard ticket == nil || ticket == active else { return }
        active = nil
        passages = []
    }

    @discardableResult
    func copy(_ row: Int, displayed: String, for ticket: Ticket, currentPage: Int?, windowActive: Bool,
              write: (String) -> Void) -> Bool {
        guard ticket == active, currentPage == ticket.page, windowActive,
              passages.indices.contains(row), passages[row].utf8.elementsEqual(displayed.utf8) else { return false }
        write(displayed)
        return true
    }
}

// Check the actual window hosting this reference, not the app's key window or another scene.
private struct ReferenceParagraphCopyAnchor: UIViewRepresentable {
    let copy: ReferenceParagraphCopy

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        copy.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

@MainActor
private struct ReferencePageReading: View {
    let blocks: [BoardBlock]
    let pages: NotePages
    let index: Int
    let paragraphCopy: ReferenceParagraphCopy
    let currentPage: @MainActor () -> Int?
    private struct Shown {
        let ticket: ReferenceParagraphCopy.Ticket
        let transcript: ReferencePageTranscript
    }

    @State private var shown: Shown?
    @State private var pendingTicket: ReferenceParagraphCopy.Ticket?
    @State private var copied: Int?

    var body: some View {
        Group {
            if let shown {
                let passages = shown.transcript.passages
                if passages.isEmpty {
                    ContentUnavailableView("本页没有可读取的文字", systemImage: "text.magnifyingglass",
                        description: Text("请回到原笔记查看手写内容、图像或附件。"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(passages.indices, id: \.self) { idx in
                                let displayed = passages[idx]
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: displayed)
                                    Button {
                                        // The action belongs to exactly the row that was rendered, not a newer same-page load.
                                        let didCopy = paragraphCopy.copy(idx, displayed: displayed, for: shown.ticket,
                                                                         currentPage: currentPage(),
                                                                         windowActive: paragraphCopy.windowIsActive) { text in
                                            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                                                          options: [.localOnly: true])
                                        }
                                        if didCopy { copied = idx }
                                    } label: {
                                        Label("复制", systemImage: copied == idx ? "checkmark" : "doc.on.doc")
                                            .frame(minWidth: 44, minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("reference-copy-paragraph-\(idx)")
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                .accessibilityElement(children: .contain)
                            }
                            Text("这里只显示可读取的文字，请回到原笔记查看其余内容。")
                                .font(.footnote)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard !Task.isCancelled, currentPage() == index else { return }
            let ticket = paragraphCopy.begin(page: index)
            pendingTicket = ticket
            let read = Task.detached(priority: .userInitiated) { [blocks, pages, index] in
                try ReferencePageTranscript.load(blocks, pages: pages, index: index)
            }
            let result = await withTaskCancellationHandler {
                await read.result
            } onCancel: { read.cancel() }
            guard !Task.isCancelled, currentPage() == index, case .success(let current) = result,
                  paragraphCopy.show(current, for: ticket) else { return }
            shown = Shown(ticket: ticket, transcript: current)
        }
        .onDisappear {
            if let pendingTicket { paragraphCopy.revoke(pendingTicket) }
        }
        .task(id: copied) { [copied] in
            guard let copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard !Task.isCancelled, self.copied == copied else { return }
            self.copied = nil
        }
    }
}

private struct ReferenceZoomImage: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> ReferenceScrollView { ReferenceScrollView(frame: .zero) }
    func updateUIView(_ view: ReferenceScrollView, context: Context) { view.show(image) }
}

private final class ReferenceScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private var previousSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        addSubview(picture)
        backgroundColor = .secondarySystemBackground
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
    }
    required init?(coder: NSCoder) { nil }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        picture.image = image
        previousSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard let image = picture.image, size.width > 0, size.height > 0 else { return }
        if previousSize != size {
            previousSize = size
            let fit = min(size.width / image.size.width, size.height / image.size.height)
            minimumZoomScale = min(1, fit)
            maximumZoomScale = max(1, fit * 4)
            setZoomScale(1, animated: false)
            picture.frame = CGRect(origin: .zero, size: image.size)
            contentSize = image.size
            minimumZoomScale = fit
            setZoomScale(fit, animated: false)
        }
        let x = max(0, (size.width - contentSize.width) / 2)
        let y = max(0, (size.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { setNeedsLayout() }
}

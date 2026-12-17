import SwiftUI
import UIKit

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
        guard !account.workspaceLocked, scope == Self.key(library, account) else { return nil }
        return library.books.first { !$0.archived && $0.id == notebook }
    }
}

struct NotebookReferenceWindow: View {
    let route: NotebookReferenceRoute?
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let route, let book = route.resolve(in: library, account: account) {
                    NotebookReferenceReader(book: book, phase: phase)
                        .id(route)
                } else {
                    ContentUnavailableView("请从书架重新打开笔记对照", systemImage: "book.closed")
                }
            }
            .navigationTitle("笔记对照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .privacySensitive()
    }
}

@MainActor
private struct NotebookReferenceReader: View {
    let book: Notebook
    let phase: ScenePhase

    private enum Contents { case pages(NoteRenderer), whiteboard(UIImage) }
    private struct LoadKey: Equatable { let active: Bool; let revision: Int }
    @State private var contents: Contents?
    @State private var page = 0
    @State private var image: UIImage?
    @State private var revision = 0
    @State private var failed = false
    @State private var paused = false

    var body: some View {
        Group {
            if phase != .active {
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
                    ReferenceZoomImage(image: image)
                        .accessibilityLabel(Text("只读快照"))
                    if case .pages(let renderer) = contents {
                        let count = renderer.pages.sheets.count
                        HStack {
                            Button { turn(page - 1) } label: { Label("上一页", systemImage: "chevron.backward") }
                                .disabled(page == 0)
                            Spacer()
                            Text(verbatim: "\(page + 1) / \(count)").monospacedDigit()
                            Spacer()
                            Button { turn(page + 1) } label: { Label("下一页", systemImage: "chevron.forward") }
                                .disabled(page + 1 >= count)
                        }
                        .padding(.horizontal)
                        Text("只读快照").font(.footnote).foregroundStyle(.secondary)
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
        .task(id: LoadKey(active: phase == .active && !paused, revision: revision)) {
            guard phase == .active, contents == nil, !failed, !paused else { return }
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            paused = true
            contents = nil
            image = nil
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { contents = nil; image = nil; failed = false }
        }
    }

    private func refresh() {
        contents = nil
        image = nil
        failed = false
        paused = false
        revision += 1
    }

    private func turn(_ next: Int) {
        guard case .pages(let renderer) = contents, renderer.pages.sheets.indices.contains(next) else { return }
        image = renderer.referencePage(next)
        page = next
    }

    @MainActor
    private func load() async {
        let store = book.store
        let read = Task.detached(priority: .utility) { () throws -> (Board?, UIImage?) in
            // A save may atomically replace the base file AND the ink suffix.
            // Don't display a transient read assembled across two revisions.
            let version = try ReferenceFileVersion(store)
            var scene = try store.load()
            try Task.checkCancellation()
            guard version == (try ReferenceFileVersion(store)) else { throw CocoaError(.fileReadUnknown) }
            if scene.pages == nil { return (nil, try BoardStore.thumbnail(scene)) }
            // No playback or export in the reader. Don't retain recorded audio
            // or full video clips for the lifetime of this additional window.
            for i in scene.blocks.indices {
                if scene.blocks[i].kind == .recording { scene.blocks[i].recording = nil }
                if scene.blocks[i].kind == .video { scene.blocks[i].data = nil }
            }
            return (scene, nil)
        }
        do {
            let (scene, whiteboard) = try await withTaskCancellationHandler {
                try await read.value
            } onCancel: { read.cancel() }
            try Task.checkCancellation()
            if let scene, let pages = scene.pages, !pages.sheets.isEmpty {
                let renderer = NoteRenderer(scene, pages: pages)
                contents = .pages(renderer)
                turn(min(page, pages.sheets.count - 1))
            } else if let whiteboard {
                contents = .whiteboard(whiteboard)
                image = whiteboard
            } else { failed = true }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct ReferenceFileVersion: Equatable {
    let inode: UInt64
    let size: Int
    let modified: Date
    let journal: String

    init(_ store: BoardStore) throws {
        // No writable paths, no fallback to an unsaved/placeholder notebook.
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let bytes = attrs[.size] as? NSNumber,
              let timestamp = attrs[.modificationDate] as? Date else { throw CocoaError(.fileReadUnknown) }
        inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        size = bytes.intValue
        modified = timestamp
        journal = store.journalStamp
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

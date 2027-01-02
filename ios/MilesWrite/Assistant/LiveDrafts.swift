import SwiftUI
import CryptoKit

/// A recovery copy never holds a full board, source image, credentials or transcript.
struct LiveDraftPage: Hashable, Sendable {
    let folder: URL

    init(workspace:String,book:UUID,sheet:UUID?,document:String?,page:Int?,
         root:URL = .applicationSupportDirectory) {
        func digest(_ key:String) -> String {
            SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
        }
        let anchor = [sheet?.uuidString ?? "board",document ?? "",String(page ?? -1)].joined(separator:"|")
        folder = root.appending(path:"Tutor/LiveDrafts/"+digest(workspace),directoryHint:.isDirectory)
            .appending(path:book.uuidString,directoryHint:.isDirectory)
            .appending(path:digest(anchor),directoryHint:.isDirectory)
    }
    struct Entry: Codable, Sendable {
        let id:UUID
        let date:Date
        let text:String
        let equation:String
        let table:[[String]]?
    }
    private func file(_ id:UUID) -> URL { folder.appending(path:id.uuidString+".json") }
    func save(_ entry:Entry) throws {
        var directory = folder
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        let bytes = try JSONEncoder().encode(entry)
        guard bytes.count <= 512*1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try bytes.write(to:file(entry.id),options:[.atomic,.completeFileProtection])
    }
    struct ReadReport: Sendable {
        let entries: [Entry]
        let unconfirmedFiles: Int
    }

    func readReport() async throws -> ReadReport {
        try Task.checkCancellation()
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        // A malformed folder isn't "no drafts". Avoid treating a failure to
        // get a fileExists answer as proof that the folder has no contents.
        let knownFolder = fm.fileExists(atPath:folder.path,isDirectory:&isDirectory)
        if knownFolder, !isDirectory.boolValue {
            throw CocoaError(.fileReadCorruptFile)
        }
        let files: [URL]
        do {
            let values = try folder.resourceValues(forKeys:[.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            files = try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        } catch let error as CocoaError where !knownFolder && (error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile) {
            return .init(entries:[],unconfirmedFiles:0)
        }
        var items = [Entry]()
        var unconfirmed = 0
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            do {
                let values = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size >= 0, size <= 512*1024 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                // Re-check the byte limit while actually reading: an entry can
                // grow after the size metadata snapshot. Never allocate the
                // remainder of an unexpectedly large file.
                let cap = 512 * 1024
                let handle = try FileHandle(forReadingFrom:url)
                defer { try? handle.close() }
                var bytes = Data()
                bytes.reserveCapacity(size)
                while bytes.count <= cap {
                    try Task.checkCancellation()
                    let remaining = cap + 1 - bytes.count
                    guard let chunk = try handle.read(upToCount:min(64*1024,remaining)), !chunk.isEmpty else { break }
                    bytes.append(chunk)
                }
                guard bytes.count <= cap else { throw CocoaError(.fileReadCorruptFile) }
                let entry = try JSONDecoder().decode(Entry.self,from:bytes)
                guard url.lastPathComponent == file(entry.id).lastPathComponent else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                items.append(entry)
            } catch {
                // Count each unverified file once. No guessed note contents,
                // no deletion or repair; another read may recover it later.
                try Task.checkCancellation()
                unconfirmed += 1
            }
        }
        try Task.checkCancellation()
        return .init(entries:items.sorted { $0.date < $1.date },unconfirmedFiles:unconfirmed)
    }

    func read() async throws -> [Entry] {
        let report = try await readReport()
        // Preserve the existing caller contract for a wholly unreadable set.
        if report.entries.isEmpty && report.unconfirmedFiles > 0 { throw CocoaError(.fileReadCorruptFile) }
        return report.entries
    }
    func remove(_ id:UUID) throws {
        if FileManager.default.fileExists(atPath:file(id).path) { try FileManager.default.removeItem(at:file(id)) }
    }
}

extension WritingDesk {
    var liveDraftPage:LiveDraftPage {
        let sheet = board.pages.flatMap { $0.sheets.indices.contains(board.currentPage) ? $0.sheets[board.currentPage].id : nil }
        // A sheet keeps its identity while the user zooms past a single-page attachment.
        let file = liveDocument.flatMap { block in
            sheet == nil || (!block.continuousPDF && Documents.pageCount(block) > 1 && TutorWritingLeaf.split(block) == nil) ? block : nil
        }
        let page = file.flatMap { item in
            item.continuousPDF ? PDFPageStrip(item).pages.first(where:{ $0.rect.contains(board.boardCenter) })?.index : item.page
        }
        var root = URL.applicationSupportDirectory
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = OpeningUITestFixture.active, fixture.holdA,
           ProcessInfo.processInfo.environment["MW_UI_LIVE_READ_REPORT"] == fixture.b.uuidString,
           library.workspace.isEmpty, !account.inAccountWorkspace, book.id == fixture.b,
           fixture.matches(book.store,book:fixture.b), fixture.matches(board.store,book:fixture.b), openingOwner() != nil {
            // Only the disposable UI fixture may use its own synthetic drafts.
            root = fixture.root
        }
        #endif
        return LiveDraftPage(workspace:library.workspace,book:book.id,sheet:sheet,document:file?.id,page:page,root:root)
    }

    func restoreLiveDrafts(_ items:[LiveDraftPage.Entry],page:LiveDraftPage,live:LiveSession) {
        guard !live.active, !live.hasBackgroundMemoRecovery(for:tutorCanvasScope),
              !showLibrary, board.ready, page == liveDraftPage,
              ownsDeskWork(account.generation), library.current.id == book.id else { return }
        startLive(at:.zero,typing:true)
        guard live.active, live.scope == tutorCanvasScope else { return }
        live.keyboard = false
        live.memos = items.map {
            LiveSession.Memo(id:$0.id,text:$0.text,plot:nil,equation:$0.equation,table:$0.table,originalPage:page,draftPage:page,restored:true)
        }
        live.selectedMemo = live.memos.last?.id
        live.memoOpen = true
    }
}

struct LiveDraftButton: View {
    let page:LiveDraftPage
    let open:([LiveDraftPage.Entry],LiveDraftPage)->Void
    private struct ReadRequest: Equatable {
        let page: LiveDraftPage
        let retry: Int
    }
    @State private var retries = 0
    @State private var loaded: ReadRequest?
    @State private var report: LiveDraftPage.ReadReport?
    @State private var failed = false

    var body: some View {
        let key = ReadRequest(page:page,retry:retries)
        VStack(alignment:.trailing,spacing:6) {
            if loaded == key {
                if let report, !report.entries.isEmpty {
                    Button {
                        guard UIApplication.shared.isProtectedDataAvailable, loaded == key else { return }
                        open(report.entries,page)
                    } label: {
                        Label(String(localized:"本页便签 · \(report.entries.count)",table:"Assistant"),systemImage:"note.text")
                            .font(.subheadline.weight(.medium)).padding(.horizontal,12).frame(minHeight:44)
                            .background(.regularMaterial,in:Capsule())
                    }.accessibilityIdentifier("live-drafts")
                }
                if failed || (report?.unconfirmedFiles ?? 0) > 0 {
                    VStack(alignment:.leading,spacing:4) {
                        if let report {
                            Text("未能确认 \(report.unconfirmedFiles) 个草稿文件。",tableName:"Assistant")
                                .accessibilityIdentifier("live-draft-unconfirmed")
                        } else {
                            Text("未能读取本页草稿",tableName:"Assistant")
                                .accessibilityIdentifier("live-draft-unconfirmed")
                        }
                        Button(String(localized:"重试读取",table:"Assistant")) { retries &+= 1 }
                            .frame(minHeight:44).accessibilityIdentifier("live-draft-retry")
                    }.font(.footnote).fixedSize(horizontal:false,vertical:true)
                        .padding(10).background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
                } else if report?.entries.isEmpty != false {
                    Color.clear.frame(width:1,height:1).allowsHitTesting(false)
                }
            } else if retries > 0 {
                ProgressView().padding(10)
                    .background(.regularMaterial,in:Capsule())
            } else {
                Color.clear.frame(width:1,height:1).allowsHitTesting(false)
            }
        }.frame(maxWidth:248,alignment:.trailing)
        .allowsHitTesting(loaded == key && (failed || (report?.unconfirmedFiles ?? 0) > 0 || report?.entries.isEmpty == false))
        .task(id:key) {
            do {
                guard UIApplication.shared.isProtectedDataAvailable else { throw CocoaError(.fileReadNoPermission) }
                let result = try await page.readReport()
                try Task.checkCancellation()
                guard retries == key.retry else { return }
                guard UIApplication.shared.isProtectedDataAvailable else { throw CocoaError(.fileReadNoPermission) }
                report = result
                failed = false
                loaded = key
            } catch {
                guard !Task.isCancelled, retries == key.retry else { return }
                report = nil
                failed = true
                loaded = key
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            report = nil
            failed = true
            loaded = nil
            retries &+= 1
        }
    }
}

extension WritingDesk {
    func retryLiveDraft(_ session:LiveSession,id:UUID) {
        defer { session.pinDraft = nil }
        guard let i = session.memos.firstIndex(where:{ $0.id == id }), session.scope == tutorCanvasScope,
              !showLibrary, ownsDeskWork(account.generation), !account.workspaceLocked, session.turn == nil,
              !session.uncertainRecoveredMemoIDs.contains(id),
              let page = session.memos[i].originalPage, page == liveDraftPage else {
            session.caption = String(localized:"请回到原题所在页",table:"Assistant")
            return
        }
        let memo = session.memos[i]
        do {
            if board.status == .failed { board.save() }
            guard board.acceptsTutorWriting else { throw CocoaError(.fileWriteUnknown) }
            let reading = LiveReading.plan(view:board.visible,pages:board.pages,current:board.currentPage,
                                           blocks:board.blocks,selected:board.selected,screenOnly:false)
            guard reading.expanded, let image = try reading.image(on:board).cgImage else { throw TutorError() }
            let leaf = TutorWritingLeaf(source:nil,page:board.currentPage,number:board.currentPage+1,area:reading.area)
            let paper = TutorWritingPage(image:"",mask:try TutorPaperMask(image),anchors:[:])
            var layout = TutorWritingLayout(leaf:leaf,paper:paper,scene:board.scene,style:TutorNotebookStyle())
            if !board.blocks.contains(where:{ $0.id == id.uuidString }) {
                guard let block = layout.memoBlock(memo,near:reading.area) else {
                    try page.save(memo.entry)
                    session.memos[i].draftPage = page
                    session.caption = String(localized:"纸边没有空位，已保留本机草稿",table:"Assistant")
                    return
                }
                let receipt = try board.appendWriting(.init(target:block.frame,blocks:[block]),question:id.uuidString,leaf:leaf)
                session.remember(receipt,in:board.scene)
            } else {
                guard let block = board.blocks.first(where:{ $0.id == id.uuidString }),
                      block.liveMemo != nil, block.text == memo.portable,
                      block.liveMemo?.table == memo.table, (block.liveMemo?.equation ?? "") == memo.equation else {
                    throw TutorError("批注已更改，请核对",table:"Assistant")
                }
            }
            board.save()
            guard board.status == .saved else { throw CocoaError(.fileWriteUnknown) }
            session.memos[i].saved = true
            try page.remove(id)
            session.memos[i].draftPage = nil
        } catch { session.caption = error.localizedDescription }
    }
}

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
    func read() async throws -> [Entry] {
        guard FileManager.default.fileExists(atPath:folder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.fileSizeKey])
        var items = [Entry]()
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  size <= 512*1024, let entry = try? JSONDecoder().decode(Entry.self,from:Data(contentsOf:url)),
                  url.lastPathComponent == file(entry.id).lastPathComponent else { continue }
            items.append(entry)
        }
        if items.isEmpty && files.contains(where:{ $0.pathExtension == "json" }) { throw CocoaError(.fileReadCorruptFile) }
        return items.sorted { $0.date < $1.date }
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
        return LiveDraftPage(workspace:library.workspace,book:book.id,sheet:sheet,document:file?.id,page:page)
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
    @State private var items = [LiveDraftPage.Entry]()
    @State private var failed = false
    var body: some View {
        Group {
            if failed { Text("未能读取本页草稿",tableName:"Assistant").font(.footnote) }
            else if !items.isEmpty {
                Button { open(items,page) } label: {
                    Label(String(localized:"本页便签 · \(items.count)",table:"Assistant"),systemImage:"note.text")
                        .font(.subheadline.weight(.medium)).padding(.horizontal,12).frame(minHeight:44)
                        .background(.regularMaterial,in:Capsule())
                }.accessibilityIdentifier("live-drafts")
            } else { Color.clear.frame(width:1,height:1).allowsHitTesting(false) }
        }.task(id:page) {
            do {
                let result = try await page.read()
                try Task.checkCancellation()
                items = result
            } catch { if !Task.isCancelled { failed = true } }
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

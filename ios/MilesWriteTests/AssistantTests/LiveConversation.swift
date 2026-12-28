import XCTest
import PencilKit
@testable import MilesWrite

extension AssistantTests {
    func testLiveVoiceLanguagesAndAmountBoundaries() {
        XCTAssertEqual(LiveNarration.automatic.resolved("我哋睇吓呢一題點計。"),.yue)
        XCTAssertEqual(LiveNarration.automatic.resolved("Consider the net sales."),.en)
        XCTAssertEqual(LiveNarration.zh.resolved("看这一行。"),.zh)
        XCTAssertEqual(LiveNarration.en.clauses("Net sales were 786,000.50. Why?"),
                       ["Net sales were 786,000.50.","Why?"])
        XCTAssertEqual(LiveNarration.zh.pack,LiveNarration.en.pack)
        XCTAssertNotEqual(LiveNarration.yue.pack,LiveNarration.en.pack)
    }

    func testLiveVoiceDownloadsShareOnlyTheCodecAndVerifyBytes() throws {
        let files = LiveVoiceFile.catalog
        XCTAssertFalse(files.isEmpty)
        XCTAssertEqual(Set(files.map(\.location)).count,files.count)
        XCTAssertTrue(files.allSatisfy { $0.digest.count == 64 && $0.bytes > 0 })
        for pack in LiveVoicePack.allCases {
            XCTAssertEqual(pack.files.filter { $0.name == "moss_tts_prefill.onnx" }.count,1)
            XCTAssertTrue(pack.files.contains { $0.name == "moss_audio_tokenizer_decode_full.onnx" })
            XCTAssertEqual(pack.files.contains { $0.name == "jyut.json" },pack == .yue)
        }
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let file = LiveVoiceFile(group:"base",name:"sample",
            digest:"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",bytes:3)
        try Data("abc".utf8).write(to:url)
        XCTAssertNoThrow(try file.verify(url))
        try Data("abd".utf8).write(to:url)
        XCTAssertThrowsError(try file.verify(url))
    }

    @MainActor func testLiveKeepsLedgerColumnsClearAndRestoresStructuredRows() throws {
        let area = CGRect(x:0,y:0,width:1000,height:1000)
        let preview = UIGraphicsImageRenderer(size:area.size).image { context in
            UIColor.white.setFill()
            context.fill(area)
            UIColor.black.setFill()
            context.fill(CGRect(x:220,y:200,width:130,height:18))
            context.fill(CGRect(x:800,y:231,width:80,height:20))
        }
        let leaf = TutorWritingLeaf(source:nil,page:0,number:1,area:area)
        let evidence = TutorWritingPage(image:"",mask:try TutorPaperMask(XCTUnwrap(preview.cgImage)),anchors:[:])
        var layout = TutorWritingLayout(leaf:leaf,paper:evidence,scene:Board(),style:TutorNotebookStyle())
        let step = LiveStep(say:"Net sales",text:"790,000 − 4,000",target:[220,200,130,18],quote:"Sales",role:"working")
        let (edit,memo) = layout.live(step)
        XCTAssertTrue(edit.blocks.isEmpty)
        XCTAssertNotNil(memo)
        XCTAssertEqual(edit.ink.first?.ink.inkType,.marker)
        let rows = [["Item","$"],["Sales","790,000"],["Net sales","786,000"]]
        let table = LiveSession.Memo(text:"**Income statement**",plot:nil,table:rows)
        let block = try XCTUnwrap(layout.memoBlock(table,near:edit.target))
        let rich = LiveMemoDocument(block)
        XCTAssertEqual(rich.rows,rows)
        XCTAssertEqual(rich.body,table.text)
        XCTAssertTrue(block.text.contains("Sales · 790,000"))
        var changed = block
        changed.text = "My own text"
        XCTAssertTrue(LiveMemoDocument(changed).rows.isEmpty)
        XCTAssertEqual(LiveMemoDocument(changed).body,changed.text)
    }

    func testLiveGroupsUnplacedNotesAndRejectsAnUnrelatedQuote() {
        let a = LiveStep(say:"One",text:"(a) Work",role:"working")
        let b = LiveStep(say:"Two",text:"(b) Result",role:"answer")
        XCTAssertNotEqual(a.inkColor,b.inkColor)
        let joined = LiveAlignment.groupNotes([a,b])
        XCTAssertEqual(joined.count,1)
        XCTAssertEqual(joined.first?.text,"(a) Work\n\n(b) Result")
        var targeted = b
        targeted.target = [310,100,120,20]
        XCTAssertNil(LiveAlignment.align(targeted,with:[]).target)
        targeted.quote = "Sales"
        let wrong = LiveAlignment.Line(text:"Sales",rect:CGRect(x:320,y:670,width:110,height:20))
        XCTAssertNil(LiveAlignment.align(targeted,with:[wrong]).target)
        let right = LiveAlignment.Line(text:"Sales",rect:CGRect(x:315,y:102,width:110,height:18))
        XCTAssertEqual(LiveAlignment.align(targeted,with:[wrong,right]).target,[315,102,110,18])
    }

    @MainActor func testLiveCaptureWaitsForTheMicrophoneAndTheFinalTranscript() {
        let session = LiveSession()
        session.active = true
        session.phase = .preparing
        session.microphone()
        XCTAssertEqual(session.phase, .preparing)
        session.phase = .finalizing
        session.transcript = "上次的试卷"
        session.microphone()
        XCTAssertEqual(session.transcript, "上次的试卷")
        XCTAssertEqual(session.phase, .finalizing)
        session.spoken = false
        session.narrate("第二题")
        XCTAssertEqual(session.displayedPhase, .answering)
        session.paused = true
        XCTAssertEqual(session.displayedPhase, .paused)
        session.end()
        XCTAssertFalse(session.active)
    }

    func testLiveWaitsForLateWordsAndAnUnfinishedSentence() {
        var gate = LiveGate()
        XCTAssertFalse(gate.sample(160, at: 0))
        XCTAssertFalse(gate.sample(160, at: 0.5))
        XCTAssertFalse(gate.sample(8, at: 1.4))
        gate.transcribed("因为")
        XCTAssertFalse(gate.sample(8, at: 1.7))
        XCTAssertFalse(gate.sample(160, at: 1.9))
        XCTAssertFalse(gate.sample(8, at: 2.8))
        gate.transcribed("因为是负号")
        XCTAssertFalse(gate.sample(8, at: 3.1))
        XCTAssertTrue(gate.sample(8, at: 3.6))
    }

    func testLiveRecognizesPageReferenceWithoutLosingFollowup() {
        XCTAssertEqual(LiveIntent.parse("好，那你帮我看下上一页吧，我记得上一页有个类似的题目。"),.page(-1,teach:true))
        XCTAssertEqual(LiveIntent.parse("你给我讲一下这道题该怎么做吧。"),.lesson)
        XCTAssertEqual(LiveIntent.parse("给我再出一道题呗"),.lesson)
        XCTAssertEqual(LiveIntent.parse("把刚才那道练习写到新页上"),.pinMemo)
        XCTAssertEqual(LiveIntent.parse("不是这个，是另外一个"),.another)
        XCTAssertEqual(LiveIntent.requestedPages("不不不，那你给我在下面新开一页再给我写道题"),1)
        XCTAssertEqual(LiveIntent.requestedPages("新开三页给这份课件总结一下笔记"),3)
        XCTAssertNil(LiveIntent.requestedPages("上一页也有类似的题"))
        XCTAssertEqual(LiveIntent.parse("帮我整理一下今天的错题吧"),.mistakes(today:true))
        XCTAssertEqual(LiveIntent.parse("笔记太多了，帮我整理一下"),.organize)
        XCTAssertEqual(LiveIntent.parse("不要整理笔记"),.lesson)
        XCTAssertEqual(LiveIntent.parse("帮我整理一下",onShelf:true),.organize)
        for request in ["不用整理了","不要整理笔记","怎么整理笔记","别打开那本笔记","不要打开 2017 年的卷子"] {
            XCTAssertEqual(LiveIntent.parse(request,onShelf:true),.lesson,request)
        }
    }

    func testLiveShelfUsesYearAndPreservesFiledAndArchivedItems() {
        let a = Notebook(id:UUID(),name:"BAFS 2017 卷一",filename:"A")
        var b = Notebook(id:UUID(),name:"2017 BAFS 第 2 卷",filename:"B")
        let c = Notebook(id:UUID(),name:"BAFS 2018",filename:"C")
        var d = Notebook(id:UUID(),name:"2017 BAFS",filename:"D")
        b.category = "原分类"
        d.archived = true
        let list = [a,b,c,d]
        let request = "你帮我找一下啊，我记得上次有一道 BFS 2017年的卷子，帮我打开一下。"
        XCTAssertEqual(LiveIntent.parse(request,onShelf:true),.find(request))
        XCTAssertEqual(LiveIntent.matches(request,list),[a.id,b.id])
        let named = Notebook(id:UUID(),name:"你的名字",filename:"E")
        XCTAssertEqual(LiveIntent.matches("帮我打开你的名字",[named]),[named.id])
        XCTAssertEqual(LiveIntent.matches("我记得上次有一道 BFS 2017年的卷子，帮我打开一下",list),[a.id,b.id])
        XCTAssertEqual(LiveIntent.categories(list).map(\.id),[a.id,c.id])
        XCTAssertTrue(LiveIntent.matches("打开一下",list).isEmpty)
        XCTAssertEqual(LiveIntent.matches("帮我找一下啊，我记得上次有一道 BFS 二零一七年的卷子，帮我打开一下",list),[a.id,b.id])
    }

    func testLiveExamChoicesKeepVolumeSeparateFromYearAndQuantity() {
        let a = Notebook(id:UUID(),name:"BAFS 2017 卷一",filename:"A")
        let b = Notebook(id:UUID(),name:"2017 BAFS 第 2 卷",filename:"B")
        let c = Notebook(id:UUID(),name:"英语词典",filename:"C")
        XCTAssertEqual(LiveIntent.matches("帮我打开一个卷子",[c,b,a]),[b.id,a.id])
        XCTAssertEqual(LiveIntent.matches("打开二零一七年卷二",[a,b,c]),[b.id])
        XCTAssertEqual(LiveIntent.choice("第二份"),1)
        XCTAssertNil(LiveIntent.choice("不要打开第二份"))
        XCTAssertNil(LiveIntent.choice("第2页"))
        var renamed = a
        renamed.name = "数学"
        XCTAssertFalse(LiveBookChoice(book:a).current(in:[renamed]))
    }

    func testLiveExamFollowUpNarrowsWithinTheOfferedPapers() {
        let ordinary = Notebook(id:UUID(),name:"数学",filename:"0")
        let a = Notebook(id:UUID(),name:"数学卷一",filename:"A")
        let b = Notebook(id:UUID(),name:"数学卷二",filename:"B")
        let c = Notebook(id:UUID(),name:"英语卷一",filename:"C")
        let books = [ordinary,a,b,c]
        let ids = LiveIntent.matches("打开一个卷子",books)
        let choices = books.filter { ids.contains($0.id) }.map { LiveBookChoice(book:$0) }
        let narrowed = LiveBookChoice.narrowed(choices,by:"数学的")
        XCTAssertEqual(narrowed.map(\.book.id),[a.id,b.id])
        XCTAssertEqual(LiveBookChoice.narrowed(narrowed,by:"卷二").map(\.book.id),[b.id])
    }

    @MainActor func testLivePermissionChangesKeepOnlySameSourceHistory() {
        let session = LiveSession()
        session.accessKey = session.prepareReading(source:"model|paper1",revision:1)
        session.previous = [["role":"assistant","content":"x = -1"]]
        let changed = session.prepareReading(source:"model|paper1",revision:2)
        XCTAssertNotEqual(session.accessKey, changed)
        XCTAssertEqual(session.previous.first?["content"],"x = -1")
        _ = session.prepareReading(source:"model|screen1",revision:nil)
        XCTAssertTrue(session.previous.isEmpty)
        XCTAssertNil(session.accessKey)
    }

    func testLiveEraseDoesNotFollowNegationOrQuotation() {
        for input in ["不要全部擦掉","先别全部擦掉","我没说要清除批注","全部擦掉？","“撤回本次”是什么意思", "怎么清除批注"] {
            XCTAssertNotEqual(LiveIntent.parse(input),.remove,input)
        }
        XCTAssertEqual(LiveIntent.parse("请帮我全部擦掉吧。"),.remove)
    }

    @MainActor func testLiveReadingIncludesOffscreenQuestionButNotRecordingsOrOtherPages() throws {
        var scene = Board.notebook()
        let pages = NotePages(sheets:[.init(),.init()])
        scene.pages = pages
        let view = CGRect(x:100,y:80,width:300,height:180)
        let offscreen = BoardBlock(kind:.text,frame:CGRect(x:90,y:800,width:360,height:90),text:"x is negative")
        let other = BoardBlock(kind:.text,frame:pages.frame(1),text:"different topic")
        let privateCard = BoardBlock(kind:.recording,title:"must not be sent",frame:view)
        scene.blocks = [other,privateCard,offscreen]
        let plan = LiveReading.plan(view:view,pages:pages,current:0,blocks:scene.blocks,selected:nil,screenOnly:false)
        XCTAssertTrue(plan.expanded)
        XCTAssertEqual(plan.area,pages.frame(0))
        let safe = try plan.sanitized(scene)
        XCTAssertEqual(safe.blocks,[offscreen])
        let image = try NoteRenderer(safe,pages:pages).liveImage(in:plan.area,sheet:0)
        XCTAssertNotNil(image.cgImage)
        let screen = LiveReading.plan(view:view,pages:pages,current:0,blocks:scene.blocks,selected:nil,screenOnly:true)
        XCTAssertNotEqual(screen.key,plan.key)
        XCTAssertEqual(screen.area,view)
        scene.blocks.append(BoardBlock(kind:.pdf,frame:offscreen.frame,data:Data([0,1])))
        XCTAssertThrowsError(try plan.sanitized(scene))
    }

    @MainActor func testFoldedLiveMemoSurvivesClosingReopeningReorderingAndTransfer() throws {
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let store = BoardStore(url:url)
        var scene = Board.notebook()
        let pages = try XCTUnwrap(scene.pages)
        let area = pages.frame(0)
        let image = UIGraphicsPDFRenderer(bounds:area).pdfData { $0.beginPage() }
        let paper = try XCTUnwrap(UIImage(systemName:"doc")?.withTintColor(.black))
        let preview = UIGraphicsImageRenderer(size:CGSize(width:128,height:192)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x:0,y:0,width:128,height:192))
            paper.draw(in:CGRect(x:0,y:0,width:8,height:8))
        }
        scene.blocks = [BoardBlock(kind:.pdf,frame:area,data:image)]
        let source = TutorWritingLeaf(source:nil,page:0,number:1,area:area)
        let evidence = TutorWritingPage(image:"",mask:try TutorPaperMask(XCTUnwrap(preview.cgImage)),anchors:[:])
        var layout = TutorWritingLayout(leaf:source,paper:evidence,scene:scene,style:TutorNotebookStyle())
        let memo = LiveSession.Memo(text:"Isolate x",plot:nil,equation:"y=x+1")
        let block = try XCTUnwrap(layout.memoBlock(memo,near:CGRect(x:300,y:400,width:12,height:12)))
        XCTAssertEqual(block.liveMemo?.document,scene.blocks.first?.id)
        XCTAssertTrue(area.contains(block.frame))
        scene.blocks.append(block)
        try store.save(scene)
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks.last,block)
        let shifted = try XCTUnwrap(pages.reordered(reopened,into:[.init(),pages.sheets[0]]))
        XCTAssertEqual(shifted.blocks.last?.id,block.id)
        XCTAssertEqual(shifted.blocks.last?.frame.minY ?? 0,block.frame.minY+NotePages.pitch,accuracy:0.001)
        var portable = Board()
        portable.blocks = [block]
        let archive = try WebBoard.encode(portable,visible:area) { _ in nil }
        let restored = try WebBoard.read(archive,viewport:area.size)
        XCTAssertEqual(restored.blocks.first?.liveMemo,block.liveMemo)
        XCTAssertEqual(restored.blocks.first?.text,block.text)
    }

    @MainActor func testLiveInsertBeforeEarlierWritingLeavesManualEditsIntact() throws {
        var scene = Board.notebook()
        let sheets = [NotePages.Sheet(),NotePages.Sheet()]
        let pages = NotePages(sheets:sheets)
        scene.pages = pages
        scene.blocks = (0..<2).map { i in
            BoardBlock(kind:.text,frame:CGRect(x:40,y:NotePages.pitch+CGFloat(40+i*100),width:280,height:46),text:"Live")
        }
        let records = try scene.blocks.map {
            try TutorWritingReceipt(question:$0.id,page:"2",location:$0.frame,blocks:[$0],strokes:[])
        }
        scene.blocks[0].text = "我修改过"
        let moved = try XCTUnwrap(pages.reordered(scene,into:[sheets[0],.init(),sheets[1]]))
        let updated = LivePages.shifted(records,from:scene,to:moved)
        let (restored,removed) = TutorWritingReceipt.removing(updated,from:moved)
        XCTAssertEqual(removed.count,1)
        XCTAssertEqual(restored.blocks.map(\.text),["我修改过"])
        let origin = LivePages.extensionOrigin(restored,view:pages.frame(1))
        XCTAssertGreaterThan(origin.y,restored.blocks[0].frame.maxY)
    }

    @MainActor func testLiveCategoriesAreAtomicAndUndoSkipsRenamedCategories() throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let library = Library(root:root)
        let first = UUID(), second = UUID()
        try library.create(.notebook(),title:"电脑编程",id:first)
        try library.create(.notebook(),title:"数学讲义",id:second)
        let books = library.books.filter { $0.id == first || $0.id == second }
        let changes = LiveIntent.categories(books)
        XCTAssertEqual(try library.applyLiveCategories(changes),2)
        try library.categorize(try XCTUnwrap(library.books.first { $0.id == first }),as:"我的课")
        XCTAssertEqual(try library.applyLiveCategories(changes,undo:true),1)
        let opened = Library(root:root)
        XCTAssertEqual(opened.books.first { $0.id == first }?.category,"我的课")
        XCTAssertNil(opened.books.first { $0.id == second }?.category)
        XCTAssertThrowsError(try opened.applyLiveCategories(changes))
        XCTAssertNil(opened.books.first { $0.id == second }?.category)
    }

    @MainActor func testLiveSwitchDiscardsTurnAndHistoryButKeepsCandidates() {
        let first = TutorCanvasShortcutScope(generation:1,workspace:"a",book:UUID(),canvas:"1")
        let second = TutorCanvasShortcutScope(generation:1,workspace:"a",book:UUID(),canvas:"2")
        let session = LiveSession(), voice = RecordingSession()
        session.begin(at:nil,voice:voice,scope:first,typing:true)
        session.candidates = [first.book,second.book]
        session.accessKey = "first"
        session.previous = [["role":"user","content":"first"]]
        session.plannedBook = second.book
        session.attach(to:second,voice:voice)
        XCTAssertNil(session.accessKey)
        XCTAssertTrue(session.previous.isEmpty)
        XCTAssertEqual(session.candidates,[first.book,second.book])
        XCTAssertTrue(session.active)
        session.submit("讲解这道题")
        session.attach(to:first,voice:voice)
        XCTAssertFalse(session.active)
        XCTAssertNil(session.turn)
        XCTAssertTrue(session.candidates.isEmpty)
    }

    @MainActor func testLiveOnlyIncludesRecordedMistakesInScopeAndDay() {
        let now = Date()
        let id = UUID()
        var item = TutorMistake(id:UUID(),book:id,bounds:nil,prompt:"Today",reason:"one",solution:"two")
        item.created = now
        var previous = item
        previous.created = now.addingTimeInterval(-172800)
        var locked = item
        locked.locked = true
        let source = [item,previous,locked]
        XCTAssertEqual(LiveMistakes.collect(source,today:true,book:nil,now:now).count,1)
        XCTAssertEqual(LiveMistakes.collect(source,today:false,book:id,now:now).count,2)
        XCTAssertTrue(LiveMistakes.collect(source,today:false,book:UUID(),now:now).isEmpty)
    }

    @MainActor func testLiveLessonKeepsSourceAndOutputPagesSeparate() throws {
        let ask = "总结第4页"
        XCTAssertNil(LiveIntent.requestedPages(ask))
        XCTAssertEqual(LiveIntent.sourcePages(ask),[4])
        let multi = "把第4到6页的内容总结成两页笔记"
        XCTAssertEqual(LiveIntent.requestedPages(multi),2)
        XCTAssertEqual(LiveIntent.sourcePages(multi),[4,5,6])
        XCTAssertEqual(LiveIntent.sourcePages("总结第十一页"),[11])
        XCTAssertEqual(LiveIntent.sourcePages("总结第 4、6 页"),[4,6])
        XCTAssertEqual(LiveIntent.sourcePages("总结第4页和第六页"),[4,6])
        XCTAssertNil(LiveIntent.requestedPages("总结第4、6页"))
        let steps = [LiveStep(say:"",mark:"circle",target:[50,90,20,10],page:1),LiveStep(say:"讲义",page:2)]
        let groups = try LivePages.compose(steps,count:2,startingAt:3)
        XCTAssertEqual(groups.count,1)
        let block = try XCTUnwrap(groups.first?.first)
        XCTAssertTrue(NotePages().frame(3).contains(block.frame))
        XCTAssertThrowsError(try LivePages.compose(Array(steps.prefix(1)),count:1,startingAt:0))
    }

    @MainActor func testLiveRetractOnAnotherPDFSpreadPreservesStudentInk() throws {
        let size = CGSize(width:200,height:300)
        let pdf = UIGraphicsPDFRenderer(bounds:CGRect(origin:.zero,size:size)).pdfData { ctx in
            for _ in 0..<4 { ctx.beginPage() }
        }
        var file = BoardBlock(kind:.pdf,frame:CGRect(x:40,y:60,width:402,height:300),
                              data:pdf,mode:"flip",pdfSizes:Array(repeating:size,count:4))
        let nib = try TutorNib(TutorStep(action:.highlight,target:"new",brush:"auto",width:0),
                               height:12,accent:"#0000FF")
        let generated = try nib.stroke([CGPoint(x:65,y:175),CGPoint(x:123,y:175)],date:Date())
        let student = try nib.stroke([CGPoint(x:65,y:195),CGPoint(x:123,y:195)],date:Date().addingTimeInterval(-10))
        var drawing = PKDrawing(strokes:[student,generated])
        var scene = Board(drawing:drawing,center:CGPoint(x:210,y:210),blocks:[file])
        let item = try TutorWritingReceipt(question:"one",page:"live",location:generated.renderBounds,
                                           blocks:[],strokes:[generated])
        let session = LiveSession()
        session.remember(item,in:scene)
        XCTAssertEqual(session.paperInk.count,1)
        XCTAssertTrue(try Documents.collectPageInk(&file,drawing:&drawing))
        file.page = 2
        scene.drawing = drawing
        scene.blocks = [file]
        XCTAssertTrue(scene.drawing.strokes.isEmpty)
        let (restored,count) = try session.removingWriting(from:scene)
        XCTAssertEqual(count,1)
        let hidden = try XCTUnwrap(restored.blocks[0].markupInk?[0])
        let kept = try PKDrawing(data:hidden)
        XCTAssertEqual(kept.strokes.map(\.groupKey),[student.groupKey])
        file.page = 0
        XCTAssertTrue(try Documents.restorePageInk(&file,drawing:&drawing))
        scene.blocks = [file]
        scene.drawing = drawing
        let (returned,removed) = try session.removingWriting(from:scene)
        XCTAssertEqual(removed,1)
        XCTAssertEqual(returned.drawing.strokes.map(\.groupKey),[student.groupKey])
    }

    func testLiveEndOfUtteranceWaitsForSpeechAndSilence() {
        var gate = LiveGate()
        XCTAssertFalse(gate.sample(18,at:0))
        XCTAssertFalse(gate.sample(10,at:4))
        XCTAssertFalse(gate.sample(130,at:4.2))
        XCTAssertFalse(gate.sample(140,at:4.6))
        XCTAssertFalse(gate.sample(12,at:5))
        XCTAssertTrue(gate.sample(10,at:5.8))
    }

    func testLiveDelayedTranscriptDoesNotCutOffSpeech() {
        var gate = LiveGate()
        XCTAssertFalse(gate.sample(160,at:0))
        gate.transcribed()
        for time in 1...5 { XCTAssertFalse(gate.sample(160,at:Double(time))) }
        XCTAssertTrue(gate.sample(10,at:6.2))
        var soft = LiveGate()
        XCTAssertFalse(soft.sample(13,at:7))
        soft.transcribed()
        XCTAssertFalse(soft.sample(10,at:8))
        XCTAssertTrue(soft.sample(10,at:9.1))
    }

    @MainActor func testLiveGraphNotesAndRecoveryWhenPaperIsFull() throws {
        let steps = try LiveStep.decode(#"[{"say":"看这个函数","equation":"y=x^2","text":"向上开口","mark":"circle","target":[70,70,40,20]},{"say":"找顶点","text":"顶点在原点"},{"say":"试一试","text":"练习"}]"#)
        let pages = try LivePages.compose(steps,count:3,startingAt:1)
        XCTAssertEqual(pages.count,3)
        let handout = try LivePages.compose([LiveStep(say:"定义。推导。例题。")],count:3,startingAt:0)
        XCTAssertEqual(handout.map { $0.first?.text },["定义。","推导。","例题。"])
        let marks = try LiveStep.decode(#"[{"target":[10,20,20,10],"mark":"circle"}]"#)
        XCTAssertEqual(marks.first?.mark,"circle")
        XCTAssertNotNil(pages.first?.last?.diagram)
        for (i,items) in pages.enumerated() {
            XCTAssertTrue(items.allSatisfy { NotePages().frame(i+1).contains($0.frame) && $0.valid })
        }
        let area = NotePages().frame(0)
        let image = UIGraphicsImageRenderer(size:area.size).image { c in
            UIColor.white.setFill(); c.fill(area)
        }
        let leaf = TutorWritingLeaf(source:nil,page:0,number:1,area:area)
        let evidence = TutorWritingPage(image:"",mask:try TutorPaperMask(XCTUnwrap(image.cgImage)),anchors:[:])
        var scene = Board.notebook()
        scene.blocks = [BoardBlock(kind:.text,frame:area,text:"手写笔记")]
        var layout = TutorWritingLayout(leaf:leaf,paper:evidence,scene:scene,style:TutorNotebookStyle())
        let (edit,memo) = layout.live(steps[0])
        XCTAssertTrue(edit.ink.isEmpty && edit.blocks.isEmpty)
        XCTAssertEqual(memo?.text,"向上开口")
        XCTAssertNotNil(memo?.plot)
        XCTAssertThrowsError(try LiveStep.decode("[{\"say\":"))
        let bad = try LiveStep.decode(#"[{"say":"解释","target":[true,0,20,20]}]"#)
        XCTAssertNil(bad.first?.target)
    }
}

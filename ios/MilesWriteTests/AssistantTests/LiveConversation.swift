import XCTest
import PencilKit
@testable import MilesWrite

extension AssistantTests {
    func testLiveRecognizesPageReferenceWithoutLosingFollowup() {
        XCTAssertEqual(LiveIntent.parse("好，那你帮我看下上一页吧，我记得上一页有个类似的题目。"),.page(-1,teach:true))
        XCTAssertEqual(LiveIntent.parse("你给我讲一下这道题该怎么做吧。"),.lesson)
        XCTAssertEqual(LiveIntent.parse("给我再出一道题呗"),.lesson)
        XCTAssertEqual(LiveIntent.parse("不是这个，是另外一个"),.another)
        XCTAssertEqual(LiveIntent.requestedPages("不不不，那你给我在下面新开一页再给我写道题"),1)
        XCTAssertEqual(LiveIntent.requestedPages("新开三页给这份课件总结一下笔记"),3)
        XCTAssertNil(LiveIntent.requestedPages("上一页也有类似的题"))
        XCTAssertEqual(LiveIntent.parse("帮我整理一下今天的错题吧"),.mistakes(today:true))
        XCTAssertEqual(LiveIntent.parse("笔记太多了，帮我整理一下"),.organize)
        XCTAssertEqual(LiveIntent.parse("不要整理笔记"),.lesson)
    }

    func testLiveShelfUsesYearAndPreservesFiledAndArchivedItems() {
        let a = Notebook(id:UUID(),name:"BAFS 2017 卷一",filename:"A")
        var b = Notebook(id:UUID(),name:"2017 BAFS 第 2 卷",filename:"B")
        let c = Notebook(id:UUID(),name:"BAFS 2018",filename:"C")
        var d = Notebook(id:UUID(),name:"2017 BAFS",filename:"D")
        b.category = "原分类"
        d.archived = true
        let list = [a,b,c,d]
        XCTAssertEqual(LiveIntent.matches("我记得上次有一道 BFS 2017年的卷子，帮我打开一下",list),[a.id,b.id])
        XCTAssertEqual(LiveIntent.categories(list).map(\.id),[a.id,c.id])
        XCTAssertTrue(LiveIntent.matches("打开一下",list).isEmpty)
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

    @MainActor func testLiveGraphNotesAndRecoveryWhenPaperIsFull() throws {
        let steps = try LiveStep.decode(#"[{"say":"看这个函数","equation":"y=x^2","text":"向上开口","mark":"circle","target":[70,70,40,20]},{"say":"找顶点","text":"顶点在原点"},{"say":"试一试","text":"练习"}]"#)
        let pages = try LivePages.compose(steps,count:3,startingAt:1)
        XCTAssertEqual(pages.count,3)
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

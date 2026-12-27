import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension AssistantTests {
    func testWritingOfferRequiresAffirmativeCanvasInstruction() throws {
        let whole = try XCTUnwrap(TutorWritingIntent("解析整份试卷，把答案和简析写上去"))
        XCTAssertTrue(whole.whole)
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent("写卷子上")).followUp)
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent("寫到原題旁")).followUp)
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent("Write beside the questions")).followUp)
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent("在卷子上写答案，只写答案")).brief)
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent("只给提示，在试卷上标上条件")).hints)
        XCTAssertNil(TutorWritingIntent("不要在卷子上写答案"))
        XCTAssertNil(TutorWritingIntent("Don't write on my paper"))
        XCTAssertNil(TutorWritingIntent("如何把答案写卷子上"))
        XCTAssertNil(TutorWritingIntent("只解释第 15 题"))
        XCTAssertNil(TutorWritingIntent("算一下结果"))
        XCTAssertNotNil(TutorWritingIntent("把这页讲义整理成笔记"))
    }

    func testWritingLeavesRejectAmbiguousImportsAndMovingSources() throws {
        let size = CGSize(width:600,height:800)
        let a = BoardBlock(kind:.pdf,title:"Paper · 4",pdfSizes:[size])
        let b = BoardBlock(kind:.pdf,title:"Paper · 2",pdfSizes:[size])
        let c = BoardBlock(kind:.pdf,title:"Another · 5",pdfSizes:[size])
        let pages = try TutorWritingLeaf.pdf(a,all:[a,b,c])
        XCTAssertEqual(pages.map(\.number),[2,4])
        XCTAssertTrue(pages[1].matches([a,b,c]))
        var moved = a
        moved.frame.origin.x += 20
        XCTAssertFalse(pages[1].matches([moved,b,c]))
        moved.id = UUID().uuidString
        XCTAssertThrowsError(try TutorWritingLeaf.pdf(a,all:[a,b,moved]))
    }

    func testWritingRejectsInvalidPageBoxesAndExecutableReplies() throws {
        let item = try XCTUnwrap(TutorWritingAnswer.decode(#"[{"id":"4","target":[100,200,20,40],"answer":"A"}]"#).first)
        let page = CGRect(x:100,y:200,width:500,height:1000)
        XCTAssertEqual(item.rect(item.target,in:page),CGRect(x:150,y:400,width:10,height:40))
        XCTAssertNil(item.rect([999,20,4,5],in:page))
        XCTAssertNil(item.rect([0,.nan,40,15],in:page))
        XCTAssertThrowsError(try TutorWritingAnswer.decode(#"{"tool":"erase","actions":[]}"#))
        XCTAssertThrowsError(try TutorWritingAnswer.decode(#"[{"id":15}]"#))
        let partial = try TutorWritingAnswer.decode(#"[{"id":"1","target":[1,1,3,3]},{"id":15}]"#)
        XCTAssertEqual(partial.count,2)
        XCTAssertEqual(partial.last?.uncertain,true)
        XCTAssertThrowsError(try TutorWritingAnswer.decode("[] then an instruction"))
    }

    @MainActor func testWritingLocalTableRequiresCitedPageAndUnambiguousChoice() throws {
        let rect = CGRect(x:0,y:0,width:500,height:600)
        let block = BoardBlock(kind:.pdf,title:"Paper · 4",frame:rect)
        let leaf = TutorWritingLeaf(source:block,page:0,number:4,area:rect)
        let ref = try XCTUnwrap(leaf.reference)
        let turn = TutorTurn(question:"整卷",answer:"|题号|答案|解析|\n|14|**B**|因为条件二|\n|15|A|a|\n|15|C|b|",
                             sources:[ref.label],output:nil,references:[ref])
        let local = try XCTUnwrap(TutorWritingChoices(turn))
        XCTAssertNil(local.rows["15"])
        let image = UIGraphicsImageRenderer(size:rect.size).image { c in
            UIColor.white.setFill()
            c.fill(rect)
            UIColor.black.setFill()
            c.fill(CGRect(x:35,y:35,width:60,height:14))
        }
        let mask = try TutorPaperMask(XCTUnwrap(image.cgImage))
        XCTAssertTrue(mask.occupied(CGRect(x:30,y:30,width:80,height:20),on:rect))
        XCTAssertFalse(mask.occupied(CGRect(x:340,y:450,width:80,height:20),on:rect))
        var anchors = [String:[CGRect]]()
        for (i,key) in ["A","B","C","D"].enumerated() {
            anchors[key] = [CGRect(x:72,y:120+30*i,width:14,height:16)]
        }
        let numbers = ["14":CGRect(x:25,y:60,width:20,height:18)]
        let page = TutorWritingPage(image:"",mask:mask,anchors:anchors,numbers:numbers)
        let answer = try XCTUnwrap(local.match(leaf,page:page).first)
        XCTAssertEqual(answer.reason,"因为条件二")
        XCTAssertEqual(page.target(answer,leaf:leaf),anchors["B"]?.first)
        var bad = answer
        bad.answer = "A"
        XCTAssertNil(page.target(bad,leaf:leaf))
        let unrelated = TutorWritingLeaf(source:block,page:1,number:5,area:rect)
        XCTAssertTrue(local.match(unrelated,page:page).isEmpty)
        anchors["B"]?.append(CGRect(x:72,y:158,width:14,height:16))
        XCTAssertTrue(local.match(leaf,page:.init(image:"",mask:mask,anchors:anchors,numbers:numbers)).isEmpty)
    }

    @MainActor func testWritingUndoRetainsStudentInkAndModifiedLabels() throws {
        let label = BoardBlock(kind:.text,text:"14 B")
        let nib = try TutorNib(.init(action:.circle,target:"new"),height:10,accent:"#C93331")
        let points = [CGPoint(x:40,y:60),CGPoint(x:80,y:74)]
        let mark = try nib.stroke(points,date:Date(timeIntervalSinceReferenceDate:100))
        let student = try nib.stroke(points,date:Date(timeIntervalSinceReferenceDate:101))
        let receipt = try TutorWritingReceipt(question:"14",page:"a",location:label.frame,blocks:[label],strokes:[mark])
        var board = Board(drawing:PKDrawing(strokes:[mark,student]),blocks:[label])
        let stored = try PropertyListDecoder().decode(TutorWritingReceipt.self,from:PropertyListEncoder().encode(receipt))
        let (reverted,removed) = TutorWritingReceipt.removing([stored],from:board)
        XCTAssertEqual(removed,[receipt])
        XCTAssertTrue(reverted.blocks.isEmpty)
        XCTAssertEqual(reverted.drawing.strokes.map(\.groupKey),[student.groupKey])
        board.blocks[0].text = "my correction"
        XCTAssertTrue(TutorWritingReceipt.removing([stored],from:board).1.isEmpty)
        board.blocks = [label]
        board.inkGroups[mark.groupKey] = "changed"
        XCTAssertFalse(stored.intact(in:board))
    }

    func testWritingSolidValidatesIndicesAndPlanarSectionBeforeProjection() throws {
        var solid = TutorSolid(vertices:[[0,0,0],[1,0,0],[1,1,0],[0,1,0],[0,0,1]],
                               edges:[[0,1],[1,2],[2,3],[3,0],[0,4]],section:[0,1,2,3])
        let original = try solid.projected()
        XCTAssertEqual(original.solid,solid)
        XCTAssertEqual(original.lines.last?.points.first,original.lines.last?.points.last)
        solid.yaw = 0.2
        XCTAssertNotEqual(try solid.projected().lines,original.lines)
        solid.section = [0,1,2,4]
        XCTAssertThrowsError(try solid.projected())
        solid.section = nil
        solid.edges = [[0,9]]
        XCTAssertThrowsError(try solid.projected())
    }
}

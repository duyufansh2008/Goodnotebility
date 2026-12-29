import XCTest
import PencilKit
@testable import MilesWrite

extension AssistantTests {
    func testLiveLayoutContractLeavesRoomForTheStudentAndIgnoresUnsafeOptions() throws {
        let words = "按题号写出过程，别把答案贴在便签里"
        let hints = "\n[50,700,900,250]"
        let guidance = LiveTeachingMode.normal.direction + "\n" + LiveNarration.zh.direction
        for personal in [true,false] {
            let value = try LiveStep.request(words,guidance:guidance,hints:hints,personal:personal)
            XCTAssertTrue(value.hasSuffix(words))
            XCTAssertTrue(value.contains(hints))
            XCTAssertLessThanOrEqual(value.utf16.count,personal ? 2400 : 2000)
            XCTAssertTrue((personal ? LiveStep.instructions : value).contains("rulePen"))
        }
        let invalid = try LiveStep.decode(##"[{"say":"check","layout":{"box":[true,10,110,50],"alternate":[960,100,99,30],"pen":"erase","color":"#zzzzzz","opacity":4,"size":false,"width":-10}}]"##)
        let design = try XCTUnwrap(invalid.first?.layout)
        XCTAssertTrue(design.boxes.isEmpty)
        XCTAssertEqual(design.pen,.text)
        XCTAssertNil(design.color)
        XCTAssertNil(design.size)
        XCTAssertEqual(design.opacity,0.65)
        XCTAssertEqual(design.width,0.8)
        XCTAssertNil(LiveTeachingMode.hint.prepare(invalid,language:.zh).first?.layout)
    }

    @MainActor func testLiveAuthorChoosesFreeformInkRulesAndFallbackAreas() throws {
        let area = CGRect(x:0,y:0,width:1000,height:1000)
        let page = UIGraphicsImageRenderer(size:area.size).image { c in
            UIColor.white.setFill()
            c.fill(area)
            UIColor.black.setFill()
            c.fill(CGRect(x:80,y:200,width:200,height:20))
        }
        let leaf = TutorWritingLeaf(source:nil,page:0,number:1,area:area)
        let paper = TutorWritingPage(image:"",mask:try TutorPaperMask(XCTUnwrap(page.cgImage)),anchors:[:])
        XCTAssertFalse(paper.mask.liveSpaces().isEmpty)
        var layout = TutorWritingLayout(leaf:leaf,paper:paper,scene:Board(),style:TutorNotebookStyle())
        let steps = try LiveStep.decode(##"""
        [
          {"say":"First","text":"(i) 48 ÷ 6 = 8","quote":"Sales","target":[80,200,200,20],"mark":"highlight","layout":{"box":[80,200,400,80],"alternate":[115,420,430,85],"pen":"pencil","color":"#334455","rule":"left","rulePen":"fountain","markColor":"#FFD071","opacity":0.3}},
          {"say":"Second","text":"(ii) 收入减去成本","layout":{"box":[125,425,230,66],"alternate":[580,310,320,95],"pen":"pencil","color":"#325B62"}},
          {"say":"Third","text":"Gross profit","layout":{"box":[60,620,690,65],"pen":"text","size":21}}
        ]
        """##)
        XCTAssertEqual(LiveAlignment.groupNotes(steps,separateParts:true).count,3)
        let (first,memo) = layout.live(steps[0])
        XCTAssertNil(memo)
        XCTAssertTrue(first.blocks.isEmpty)
        let marker = try XCTUnwrap(first.ink.first)
        XCTAssertEqual(marker.ink.inkType,.marker)
        XCTAssertEqual(try XCTUnwrap(marker.path.first).opacity,0.3,accuracy:0.01)
        XCTAssertTrue(first.ink.contains { $0.ink.inkType == .fountainPen })
        XCTAssertTrue(first.ink.contains { $0.ink.inkType == .pencil })
        XCTAssertTrue(first.ink.dropFirst().allSatisfy { $0.renderBounds.minY > 400 })
        let (second,other) = layout.live(steps[1])
        XCTAssertNil(other)
        let label = try XCTUnwrap(second.blocks.first)
        XCTAssertEqual(label.text,steps[1].text)
        XCTAssertEqual(label.color,"#325B62")
        XCTAssertEqual(label.frame.minX,580,accuracy:0.01)
        XCTAssertTrue(second.ink.isEmpty)
        let (third,_) = layout.live(steps[2])
        XCTAssertEqual(third.blocks.first?.size,21)
        var sticky = steps[2]
        sticky.memo = true
        XCTAssertNotNil(layout.live(sticky).1)
    }

    @MainActor func testLiveVoiceMeterFollowsSamplesAndClearsOnInterrupt() {
        let session = LiveSession()
        session.active = true
        session.meter(TutorSpeech.amplitude(-150))
        XCTAssertEqual(session.level,0)
        session.meter(TutorSpeech.amplitude(-6))
        let peak = session.level
        XCTAssertGreaterThan(peak,0.7)
        for _ in 0..<10 { session.meter(0) }
        XCTAssertLessThan(session.level,0.01)
        XCTAssertEqual(session.samples.count,7)
        session.interrupt()
        XCTAssertTrue(session.samples.isEmpty)
    }
}

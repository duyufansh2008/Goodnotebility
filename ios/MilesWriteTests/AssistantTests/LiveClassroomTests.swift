import XCTest
import UIKit
@testable import MilesWrite

extension AssistantTests {
    func testLiveTitleAbbreviationAndCompoundQuestion() throws {
        let first = Notebook(id:UUID(),name:"2020 ba p1",filename:"A")
        let second = Notebook(id:UUID(),name:"2020 ba p2",filename:"B")
        let other = Notebook(id:UUID(),name:"2021 ba p1",filename:"C")
        for command in ["打开 2020 BA P1，讲第五题 B","開二零二零年 BA Paper One，講第五題 B",
                        "Open 2020 BA paper 1 and explain question 5(b)"] {
            XCTAssertEqual(LiveIntent.parse(command,onShelf:true),.find(command))
            let parts = try XCTUnwrap(LiveStudyCommand.split(command))
            XCTAssertEqual(LiveIntent.matches(parts.book,[other,second,first]),[first.id])
            XCTAssertEqual(LiveStudyCommand.question(parts.lesson)?.label,"5(B)")
        }
        let sample = try XCTUnwrap(LiveStudyCommand.split("帮我打开 2020 年 BA Paper 1，找到第五题 B，用粤语讲解，先不要告诉我答案。"))
        XCTAssertEqual(LiveIntent.matches(sample.book,[other,second,first]),[first.id])
        XCTAssertEqual(LiveStudyCommand.question(sample.lesson)?.label,"5(B)")
        XCTAssertEqual(LiveStudyCommand.narration(sample.lesson),.yue)
        XCTAssertEqual(LiveTeachingMode(sample.lesson),.hint)
        XCTAssertTrue(LiveStudyCommand.isKey("2020 BA P1 MS"))
        XCTAssertNil(LiveStudyCommand.question("请读第5页"))
        XCTAssertEqual(LiveStudyCommand.question("Explain question five part B")?.label,"5(B)")
        XCTAssertEqual(LiveStudyCommand.question("Question 5 and then stop")?.label,"5")
        XCTAssertEqual(LiveStudyCommand.question("讲 5(B)")?.label,"5(B)")
        for words in ["唔好開 2020 BA P1","不要打开2020 BA P1，讲第五题","Don’t open the 2020 paper"] {
            XCTAssertEqual(LiveIntent.parse(words,onShelf:true),.lesson)
        }
    }

    @MainActor func testLiveThreeLanguageGatesAndInterruptionCue() {
        for words in ["因為","跟住","because","and then","我想问"] {
            var gate = LiveGate()
            XCTAssertFalse(gate.sample(150,at:0))
            XCTAssertFalse(gate.sample(160,at:0.4))
            gate.transcribed(words)
            XCTAssertFalse(gate.sample(7,at:1.9))
            XCTAssertFalse(gate.settling)
            XCTAssertTrue(gate.sample(8,at:3))
        }
        XCTAssertTrue(LiveSession.interruption("等陣，呢個點計",echo:"我哋睇吓呢一行"))
        XCTAssertFalse(LiveSession.interruption("等一下",echo:"等一下再看这一题"))
        XCTAssertFalse(LiveSession.interruption("subtract",echo:"See this line"))
        XCTAssertEqual(LiveNarration.spokenText("2020年 P1 5(B)",language:.yue),"二零二零年 卷1 第5題 B")
        XCTAssertEqual(LiveNarration.spokenText("Returns inwards (4,000)",language:.en),"Returns inwards negative 4,000")
        XCTAssertEqual(LiveNarration.spokenText("销售退回 (4,000)",language:.zh),"销售退回 負4,000")
        XCTAssertEqual(LiveNarration.spokenText("Question (4)",language:.en),"Question (4)")
    }

    func testLiveOnlySpeaksAClosedObservation() {
        XCTAssertNil(LiveStep.opening(#"[{"role":"observe","say":"Look at }"#))
        XCTAssertNil(LiveStep.opening(#"[{"say":"42","role":"answer"}]"#))
        XCTAssertNil(LiveStep.opening(#"[{"say":"Look","role":"observe","text":"42"}]"#))
        let opening = LiveStep.opening(#"[{"say":"Look at \"Sales\" }","role":"observe"},{"say":"#)
        XCTAssertEqual(opening?.say,"Look at \"Sales\" }")
        let hint = LiveTeachingMode("先不要告诉我答案")
        let steps = hint.prepare([LiveStep(say:"786000",text:"answer",table:[["786000"]],role:"answer")],language:.zh)
        XCTAssertEqual(steps.count,1)
        XCTAssertFalse(steps[0].say.contains("786"))
        XCTAssertEqual(steps[0].text,"")
        XCTAssertNil(steps[0].table)
    }

    func testLiveDetailRejectsDuplicateLabelsAndSeparatesSubquestions() throws {
        func line(_ text:String,_ y:CGFloat) -> LiveAlignment.Line {
            .init(text:text,rect:CGRect(x:60,y:y,width:64,height:22))
        }
        let region = [line("5.",30),line("(A)",66),line("(B)",315),line("(a)",370),line("6.",777)]
        let target = LiveStudyCommand.Question(number:5,part:"B")
        let area = try XCTUnwrap(LivePageIndex.region(target,lines:region))
        XCTAssertEqual(area.minY,306)
        XCTAssertEqual(area.maxY,777)
        XCTAssertNil(LivePageIndex.region(target,lines:region+[line("(B)",420)]))
        XCTAssertNil(LivePageIndex.region(target,lines:region+[line("5.",500)]))
        let parts = [LiveStep(say:"A",text:"(A) joint venture"),LiveStep(say:"B",text:"(B) net sales")]
        XCTAssertEqual(LiveAlignment.groupNotes(parts,separateParts:true).count,2)
    }

    @MainActor func testLiveDraftSurvivesRestartInExactlyOneBookAndSheet() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let book = UUID(), sheet = UUID()
        func page(_ scope:String,_ id:UUID,_ leaf:UUID) -> LiveDraftPage {
            .init(workspace:scope,book:id,sheet:leaf,document:nil,page:nil,root:root)
        }
        let first = LiveSession.Memo(text:"Net sales",plot:nil,table:[["Sales","790000"]])
        let second = LiveSession.Memo(text:"Expenses",plot:nil)
        let session = LiveSession()
        session.stage(first,on:page("a",book,sheet))
        session.stage(second,on:page("a",book,sheet))
        session.selectedMemo = first.id
        XCTAssertEqual(session.currentMemo?.id,first.id)
        XCTAssertTrue(session.unprotectedMemos.isEmpty)
        try session.discard(second)
        session.end()
        let restored = try await page("a",book,sheet).read()
        XCTAssertEqual(restored.map(\.id),[first.id])
        XCTAssertEqual(restored.first?.table,first.table)
        for wrong in [page("b",book,sheet),page("a",UUID(),sheet),page("a",book,UUID())] {
            let entries = try await wrong.read()
            XCTAssertTrue(entries.isEmpty)
        }
    }

    func testLiveDecimalVerificationAndPartialRanges() {
        let table = [["Item","$"],["Sales","790,000"],["Less: Returns inwards","(4,000)"],["Net sales","786,000"]]
        XCTAssertEqual(LiveCalculation.row(table,at:3)?.matches,true)
        XCTAssertEqual(LiveCalculation.check("790,000 − 4,000 = 785,000")?.matches,false)
        XCTAssertEqual(LiveCalculation.check("0.10 + 0.20 = 0.30")?.matches,true)
        XCTAssertNil(LiveCalculation.check("1 ÷ 0 = 0"))
        XCTAssertTrue(LiveVoiceFile.acceptsRange("bytes 4-7/8",offset:4,end:7,total:8,size:4))
        XCTAssertFalse(LiveVoiceFile.acceptsRange("bytes 0-3/8",offset:4,end:7,total:8,size:4))
        XCTAssertFalse(LiveVoiceFile.acceptsRange("bytes 4-7/8",offset:4,end:7,total:8,size:3))
    }

    @MainActor func testLiveOpeningInterruptPreservesOnlyTheDeliveredObservation() throws {
        let session = LiveSession()
        session.active = true
        session.spoken = false
        session.streaming = .init(source:"a",area:.zero,question:"Why?",revision:1,remaining:[],needsResponse:true)
        session.observation = "Compare the two rows"
        session.narrate("Compare the two rows")
        session.interrupt()
        XCTAssertTrue(session.canContinue)
        let checkpoint = try XCTUnwrap(session.resumePlan(continuing:true,source:"a",area:.zero,revision:1))
        XCTAssertTrue(checkpoint.needsResponse)
        XCTAssertEqual(checkpoint.deliveredObservation,"Compare the two rows")
        XCTAssertEqual(session.previous.last?["content"],checkpoint.deliveredObservation)
        XCTAssertThrowsError(try session.resumePlan(continuing:true,source:"a",area:.zero,revision:2))
    }

    @MainActor func testLiveOnlyRetainsDeliveredSteps() {
        let session = LiveSession()
        session.active = true
        _ = session.prepareReading(source:"pageA",revision:9)
        session.finishStep("Sales",question:"Explain")
        session.finishStep("Returns",question:"Explain")
        session.checkpoints = [.init(source:"pageA",area:.zero,question:"Explain",revision:9,remaining:[.init(say:"Answer")],written:true)]
        session.interrupt()
        XCTAssertEqual(session.previous.last?["content"],"Sales\nReturns")
        XCTAssertEqual(session.checkpoints.last?.written,true)
        XCTAssertThrowsError(try session.resumePlan(continuing:true,source:"pageB",area:.zero,revision:9))
        _ = session.prepareReading(source:"pageB",revision:9)
        XCTAssertTrue(session.checkpoints.isEmpty)
        XCTAssertTrue(session.previous.isEmpty)
    }
}

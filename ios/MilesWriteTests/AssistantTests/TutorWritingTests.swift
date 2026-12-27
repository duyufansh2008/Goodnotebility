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
        for request in ["把答案圈上去", "所有答案填上去", "帮我把正确选项圈出来", "把答案标在上面"] {
            XCTAssertNotNil(TutorWritingIntent(request), request)
        }
        let page = try XCTUnwrap(TutorWritingIntent("這一頁全部答案畫上去，包含解析"))
        XCTAssertTrue(page.currentPageOnly)
        XCTAssertFalse(page.whole)
        XCTAssertNil(TutorWritingIntent("先不要把答案画上去"))
        XCTAssertNil(TutorWritingIntent("如何把答案画上去"))
        XCTAssertNil(TutorWritingIntent("画一条抛物线"))
        XCTAssertNil(TutorWritingIntent("不要在卷子上写答案"))
        XCTAssertNil(TutorWritingIntent("Don't write on my paper"))
        XCTAssertNil(TutorWritingIntent("如何把答案写卷子上"))
        XCTAssertNil(TutorWritingIntent("只解释第 15 题"))
        XCTAssertNil(TutorWritingIntent("算一下结果"))
        XCTAssertNotNil(TutorWritingIntent("把这页讲义整理成笔记"))
    }

    func testWritingRecognizesPlacementAcrossDictatedClausesWithoutTreatingQuestionsAsCommands() throws {
        for request in ["在每个题的题号下面写答案", "答案写在题号下方", "每道題的題號底下，幫我填上答案",
                        "Write answers below each question number"] {
            let intent = try XCTUnwrap(TutorWritingIntent(request),request)
            XCTAssertEqual(intent.placement,.belowNumber)
            XCTAssertFalse(intent.followUp)
        }
        for request in ["每题下面的空白处写上解析","解答请写在每道题的下方","把答案写在每个题目下面",
                        "Write explanations under each problem"] {
            let intent = try XCTUnwrap(TutorWritingIntent(request),request)
            XCTAssertEqual(intent.placement,.belowQuestion)
            XCTAssertTrue(intent.whole)
        }
        let page = try XCTUnwrap(TutorWritingIntent("只在这页每题的空白处写解析"))
        XCTAssertTrue(page.currentPageOnly && page.checkCoverage)
        XCTAssertFalse(page.whole)
        for request in ["我写在题号下面的答案对吗", "题号下面写着什么", "题号下方的公式是什么意思",
                        "不要在每道题下方写答案", "如何把答案写在题号下面", "填空题的空白处是什么意思",
                        "只在聊天里回答，答案不要写到卷面", "仔细研究整张卷子，告诉我每道题的答案"] {
            XCTAssertNil(TutorWritingIntent(request),request)
        }
    }

    @MainActor func testWritingUnderNumberUsesTwoClearSpacesAndStopsBeforeNextQuestion() throws {
        let area = CGRect(x:0,y:0,width:600,height:800)
        let image = UIGraphicsImageRenderer(size:area.size).image { c in
            UIColor.white.setFill()
            c.fill(area)
            UIColor.black.setFill()
            c.fill(CGRect(x:40,y:105,width:18,height:16))
            c.fill(CGRect(x:82,y:105,width:480,height:90))
        }
        let mask = try TutorPaperMask(XCTUnwrap(image.cgImage))
        let number = CGRect(x:40,y:105,width:18,height:16)
        let leaf = TutorWritingLeaf(source:nil,page:0,number:1,area:area)
        let item = TutorWritingAnswer(id:"14",target:[100,160,20,24],quote:"B",mark:"circle",
                                      answer:"B",reason:"两项相加",space:[132,286,340,80])
        let next = CGRect(x:40,y:320,width:18,height:16)
        var paper = TutorWritingPage(image:"",mask:mask,anchors:[:],numbers:["14":number,"15":next])
        var layout = TutorWritingLayout(leaf:leaf,paper:paper,scene:Board(),style:TutorNotebookStyle())
        let edit = try layout.prepare(item,brief:false,hints:false,placement:.belowNumber)
        XCTAssertTrue(edit.ink.isEmpty)
        XCTAssertEqual(edit.blocks.count,2)
        let answer = try XCTUnwrap(edit.blocks.first)
        let reason = try XCTUnwrap(edit.blocks.last)
        XCTAssertEqual(answer.text,"B")
        XCTAssertEqual(answer.frame.midX,number.midX,accuracy:1)
        XCTAssertGreaterThan(answer.frame.minY,number.maxY)
        XCTAssertTrue(reason.text.contains("两项相加"))
        XCTAssertGreaterThan(reason.frame.minY,195)
        XCTAssertLessThan(reason.frame.maxY,next.minY)
        XCTAssertFalse(answer.frame.intersects(reason.frame))
        XCTAssertFalse(mask.occupied(reason.frame,on:area))

        // A previous user note blocks the precise answer slot. Keep both parts
        // together in the verified space instead of covering that note.
        let occupied = BoardBlock(kind:.text,frame:CGRect(x:10,y:122,width:60,height:80),text:"mine")
        var crowded = TutorWritingLayout(leaf:leaf,paper:paper,scene:Board(blocks:[occupied]),style:TutorNotebookStyle())
        let combined = try crowded.prepare(item,brief:false,hints:false,placement:.belowNumber)
        XCTAssertEqual(combined.blocks.count,1)
        let label = try XCTUnwrap(combined.blocks.first)
        XCTAssertTrue(label.text.contains("B") && label.text.contains("两项相加"))
        XCTAssertFalse(occupied.frame.intersects(label.frame))
        paper.numbers["15"] = CGRect(x:40,y:130,width:18,height:16)
        var full = TutorWritingLayout(leaf:leaf,paper:paper,scene:Board(),style:TutorNotebookStyle())
        XCTAssertThrowsError(try full.prepare(item,brief:false,hints:false,placement:.belowNumber))
    }

    @MainActor func testWritingExamRequestRetryAndContinuationRequireSamePlan() throws {
        let input = TutorInput(text:"全部答案画上去，包含解析")
        let identity = TutorSendPlan.Identity(workspace:"guest",book:UUID(),thread:UUID(),board:"board",
            scope:"fixture",generation:7,revision:nil,permissionEpoch:nil,target:.managed)
        func plan(_ textOnly:Bool) -> TutorSendPlan {
            TutorSendPlan(identity:identity, access:.init(target:.managed),input:input,forced:false,canvas:false,
                privateContext:true,pendingEdit:false,selection:nil,selectedObject:nil,hasAttachment:false,
                pinned:false,textOnly:textOnly,includeBoard:true,inspect:true,includeHistory:true,
                includeMemory:false,permitsPublicRoute:false)
        }
        let policy = plan(false)
        let source = TutorInput.FirstQuestionSource(canvas:"exam",revision:7,viewport:.zero)
        let intent = try XCTUnwrap(TutorWritingIntent.offer(for:input,policy:policy,retry:nil,source:source))
        XCTAssertTrue(intent.whole)
        XCTAssertFalse(intent.brief || intent.hints || intent.followUp)
        var retry = input.withoutWebSearch().frozenForRetry(policy)
        retry.firstQuestionSource = source
        for attempt in [retry,retry.continuing("只给提示")] {
            let result = try XCTUnwrap(TutorWritingIntent.offer(for:attempt,policy:policy,retry:retry,source:source))
            XCTAssertTrue(result.whole)
            XCTAssertFalse(result.hints)
            XCTAssertThrowsError(try TutorWritingIntent.offer(for:attempt,policy:policy,retry:nil,source:source))
            XCTAssertThrowsError(try TutorWritingIntent.offer(for:attempt,policy:policy,retry:retry,source:nil))
            XCTAssertThrowsError(try TutorWritingIntent.offer(for:attempt,policy:plan(true),retry:retry,source:source))
        }
        XCTAssertThrowsError(try TutorWritingIntent.offer(for:input,policy:plan(true),retry:nil,source:source))
        let empty = TutorInput(text:"")
        let unfamiliar = TutorInput(text:"整份试卷请按顺序给出答案和理由")
        XCTAssertNil(try TutorWritingIntent.offer(for:unfamiliar,policy:policy,retry:nil,source:source))
        XCTAssertEqual(TutorWritingIntent.manualInput(draft:unfamiliar,retry:retry,policy:policy),unfamiliar)
        XCTAssertEqual(TutorWritingIntent.manualInput(draft:empty,retry:retry,policy:policy),retry)
        XCTAssertNil(TutorWritingIntent.manualInput(draft:empty,retry:nil,policy:policy))
        XCTAssertNil(TutorWritingIntent.manualInput(draft:unfamiliar,retry:retry,policy:plan(true)))
        XCTAssertNil(TutorWritingIntent.manualInput(draft:TutorInput(text:"附件",pages:["one"]),retry:nil,policy:policy))
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent.offer(for:unfamiliar,policy:policy,retry:nil,source:source,manual:true)).whole)
        XCTAssertThrowsError(try TutorWritingIntent.offer(for:retry,policy:policy,retry:retry,source:nil,manual:true))
        XCTAssertNil(try TutorWritingIntent.offer(for:TutorInput(text:"不要写在题号下面"),policy:policy,retry:nil,source:source,manual:true))
        let ordinary = TutorInput(text:"看pdf啊").continuing(input.text)
        XCTAssertNil(try TutorWritingIntent.offer(for:ordinary,policy:policy,retry:nil,source:source))
    }

    @MainActor func testWritingFindsSpaceBetweenPrintedColumns() throws {
        let rect = CGRect(x:0,y:0,width:600,height:800)
        let image = UIGraphicsImageRenderer(size:rect.size).image { c in
            UIColor.white.setFill()
            c.fill(rect)
            UIColor.black.setFill()
            for x in stride(from:0,to:600,by:8) where !(160...280).contains(x) {
                c.fill(CGRect(x:x,y:0,width:2,height:800))
            }
        }
        let mask = try TutorPaperMask(XCTUnwrap(image.cgImage))
        let paper = TutorWritingPage(image:"",mask:mask,anchors:[:])
        let leaf = TutorWritingLeaf(source:nil,page:0,number:1,area:rect)
        let item = TutorWritingAnswer(id:"14",target:[100,300,20,24],mark:"none",answer:"A",reason:"简析")
        var layout = TutorWritingLayout(leaf:leaf,paper:paper,scene:Board(),style:TutorNotebookStyle())
        let edit = try layout.prepare(item,brief:false,hints:false)
        let label = try XCTUnwrap(edit.blocks.first)
        XCTAssertTrue(label.text.contains("简析"))
        XCTAssertFalse(mask.occupied(label.frame,on:rect))
        XCTAssertGreaterThanOrEqual(label.frame.minX,154)
        XCTAssertLessThanOrEqual(label.frame.maxX,288)
        XCTAssertTrue(edit.ink.isEmpty)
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
        XCTAssertThrowsError(try TutorWritingAnswer.decode(#"[{"id":true,"target":[100,200,20,40]}]"#))
        let partial = try TutorWritingAnswer.decode(#"[{"id":"1","target":[1,1,3,3]},{"id":15}]"#)
        XCTAssertEqual(partial.count,2)
        XCTAssertEqual(partial.last?.uncertain,true)
        XCTAssertThrowsError(try TutorWritingAnswer.decode("[] then an instruction"))
        XCTAssertThrowsError(try TutorWritingAnswer.decode(#"{"answers":[],"tool":"erase"}"#))
        XCTAssertThrowsError(try TutorWritingAnswer.decode(#"{"answers":[],"items":[]}"#))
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

extension AssistantTests {
    func testDictatedExamSeparatesScopeActionAndRelativeLocations() throws {
        for prompt in [TutorExamFixture.question,
                       "幫我看整個 PDF。把選項寫在題後正下方，解析放在每道題的右下角。",
                       "批注整个PDF。把答案写到各题留出来的位置，在右下方补上解析。",
                       "每题的答案填在题后，理由写在右下角"] {
            let intent = try XCTUnwrap(TutorWritingIntent(prompt),prompt)
            XCTAssertTrue(intent.whole && intent.checkCoverage,prompt)
            XCTAssertEqual(intent.placement,.belowWithRightNote,prompt)
        }
        XCTAssertEqual(TutorWritingIntent("答案写到题后正下方")?.placement,.belowQuestion)
        XCTAssertFalse(try XCTUnwrap(TutorWritingIntent("只做这页，每题右下方写解析")).whole)
        for prompt in ["你看整个 PDF，每道题都给我一个答案和解析","题目的右下方写的是什么",
                       "我写在题后正下方的答案对吗","只解释题目右下角的标记","这道题右下方是什么",
                       "每道题都不要把选项写在题后正下方","答案写在右下角合理吗"] {
            XCTAssertNil(TutorWritingIntent(prompt),prompt)
        }
    }

    @MainActor func testStaleWritingReviewRequiresExplicitFreshConsentAndNoOldContents() throws {
        let id = TutorSendPlan.Identity(workspace:"guest",book:UUID(),thread:UUID(),board:"book",
            scope:"fixture",generation:7,revision:nil,permissionEpoch:nil,target:.managed)
        let request = TutorInput(text:TutorExamFixture.question)
        func plan(_ selection:String?, textOnly:Bool = false) -> TutorSendPlan {
            TutorSendPlan(identity:id,access:.init(target:.managed),input:request,forced:false,canvas:false,
                privateContext:false,pendingEdit:false,selection:nil,selectedObject:selection,hasAttachment:false,
                pinned:false,textOnly:textOnly,includeBoard:true,inspect:false,includeHistory:true,
                includeMemory:false,permitsPublicRoute:false)
        }
        let source = TutorInput.FirstQuestionSource(canvas:"exam",revision:2,viewport:.zero)
        var failed = request.withoutWebSearch().frozenForRetry(plan(nil))
        failed.firstQuestionSource = source
        failed.previousAnswer = "我会按整份试卷逐题填写答案"
        let changed = plan("five")
        XCTAssertThrowsError(try TutorWritingIntent.offer(for:failed,policy:changed,retry:failed,source:source))
        let clean = try XCTUnwrap(TutorWritingIntent.reviewText(failed,retry:failed,policy:changed,source:source))
        XCTAssertEqual(clean.prompt,request.text)
        XCTAssertNil(clean.frozenPlan)
        XCTAssertNotEqual(clean.id,failed.id)
        XCTAssertTrue(clean.forbidsWebSearch)
        XCTAssertTrue(try XCTUnwrap(TutorWritingIntent.offer(for:clean,policy:changed,retry:failed,source:source,manual:true)).whole)
        XCTAssertNil(TutorWritingIntent.reviewText(failed,retry:failed,policy:plan("five",textOnly:true),source:source))
        XCTAssertNil(TutorWritingIntent.reviewText(failed,retry:failed,policy:changed,source:nil))
        XCTAssertNil(TutorWritingIntent.reviewText(failed,retry:nil,policy:changed,source:source))
        XCTAssertNil(TutorWritingIntent.reviewText(failed,retry:failed,policy:changed,
            source:.init(canvas:"other",revision:2,viewport:.zero)))
    }
}

extension AssistantTests {
    @MainActor func testLowerRightLayoutRejectsMisplacedHintsAndKeepsStudentNotes() throws {
        let area = CGRect(x:0,y:0,width:768,height:1086)
        let image = UIGraphicsImageRenderer(size:area.size).image { c in
            UIColor.white.setFill()
            c.fill(area)
            UIColor.black.setFill()
            c.fill(CGRect(x:80,y:170,width:415,height:120))
        }
        let page = TutorWritingPage(image:"",mask:try TutorPaperMask(XCTUnwrap(image.cgImage)),
            anchors:[:],numbers:["14":CGRect(x:80,y:170,width:25,height:18),
                                "15":CGRect(x:80,y:380,width:25,height:18)])
        let leaf = TutorWritingLeaf(source:nil,page:0,number:4,area:area)
        let student = BoardBlock(kind:.text,frame:CGRect(x:602,y:305,width:143,height:65),text:"原有笔记")
        let row = TutorWritingAnswer(id:"14",target:[102,156,35,20],quote:"14",answer:"A",reason:"不影响毛利",
                                     space:[100,360,340,70],answerSpace:[150,190,70,60])
        var layout = TutorWritingLayout(leaf:leaf,paper:page,scene:Board(blocks:[student]),style:TutorNotebookStyle())
        let edit = try layout.prepare(row,brief:false,hints:false,placement:.belowWithRightNote)
        XCTAssertEqual(edit.blocks.count,2)
        let answer = try XCTUnwrap(edit.blocks.first)
        let reason = try XCTUnwrap(edit.blocks.last)
        XCTAssertEqual(answer.text,"A")
        XCTAssertGreaterThan(answer.frame.minY,290)
        XCTAssertGreaterThan(reason.frame.minX,area.midX)
        XCTAssertLessThan(edit.bounds.maxY,380)
        XCTAssertFalse(reason.frame.intersects(student.frame))
        XCTAssertFalse(answer.frame.intersects(reason.frame))
    }
}

extension AssistantTests {
    func testHowToSolveIsPartOfAnAnnotationButHowToOperateIsNotAnInstruction() throws {
        let command = try XCTUnwrap(TutorWritingIntent(TutorExamFixture.pencilRequest))
        XCTAssertTrue(command.whole && command.ink.pencil && command.ink.highlight && command.ink.circle)
        XCTAssertEqual(command.placement,.belowNumber)
        for input in ["用铅笔把整张卷子的答案写在题号下，解释每道题如何判断",
                      "帮我把答案写在题号下面并告诉我怎么选，怎么计算",
                      "先讲一下如何判断，再把每题答案填到卷子上",
                      "請把答案寫在題號下面，講解怎麼計算",
                      "Write the answers below each question number and explain how to solve it"] {
            XCTAssertNotNil(TutorWritingIntent(input),input)
        }
        for input in ["如何把每一道题的答案写在题号下方","怎么用铅笔写在 PDF 上并用荧光笔画圈",
                      "把答案写在题号下面，怎么操作？","如何判断我写在题号下面的答案对不对",
                      "只在聊天里告诉我怎么判断，不要用铅笔写在题号下面",
                      "整卷答案和解析都写在聊天里", "每道题答案都写在对话框里",
                      "How do I write answers on a PDF?", "解释一下这道题怎么判断"] {
            XCTAssertNil(TutorWritingIntent(input),input)
        }
    }

    @MainActor func testOptionalInkCannotCoverNotesOrMarkNextQuestion() throws {
        let area = CGRect(x:0,y:0,width:600,height:800)
        let image = UIGraphicsImageRenderer(size:area.size).image { c in
            UIColor.white.setFill()
            c.fill(area)
            UIColor.black.setFill()
            c.fill(CGRect(x:105,y:110,width:410,height:90))
            c.fill(CGRect(x:112,y:341,width:12,height:12))
        }
        let mask = try TutorPaperMask(XCTUnwrap(image.cgImage))
        let page = TutorWritingPage(image:"",mask:mask,anchors:[:],
            numbers:["14":CGRect(x:45,y:105,width:18,height:16),"15":CGRect(x:45,y:320,width:18,height:16)])
        let leaf = TutorWritingLeaf(source:nil,page:0,number:1,area:area)
        let item = TutorWritingAnswer(id:"14",target:[76,130,30,20],quote:"14",answer:"利润",reason:"简析",
                                      choiceBox:[185,425,24,22],highlightBox:[220,140,120,21])
        let student = BoardBlock(kind:.text,frame:CGRect(x:111,y:109,width:135,height:45),text:"原有笔记")
        var layout = TutorWritingLayout(leaf:leaf,paper:page,scene:Board(blocks:[student]),style:TutorNotebookStyle())
        let edit = try layout.prepare(item,brief:false,hints:false,placement:.belowNumber,
                                      ink:.init(pencil:true,circle:true,highlight:true))
        XCTAssertTrue(edit.ink.isEmpty)
        XCTAssertTrue(edit.blocks.contains { $0.text.contains("利润") })
        XCTAssertTrue(edit.blocks.allSatisfy { !$0.frame.intersects(student.frame) && $0.frame.maxY < 320 })
        var unsafe = item
        unsafe.answer = "B"
        layout = TutorWritingLayout(leaf:leaf,paper:page,scene:Board(blocks:[student]),style:TutorNotebookStyle())
        let letters = try layout.prepare(unsafe,brief:false,hints:false,placement:.belowNumber,
                                         ink:.init(pencil:false,circle:true,highlight:true))
        XCTAssertTrue(letters.ink.isEmpty)
    }
}

extension AssistantTests {
    @MainActor func testLineOCRAndMalformedOptionalMarksDoNotDiscardThePencilAnswer() throws {
        let response = #"[{"id":14,"target":[90,100,25,20],"quote":14,"answer":"A","reason":"计入其他收入","choiceBox":[200,180,25,20],"highlightBox":"none"},{"id":15,"target":[90,320,25,20],"answer":"B","choiceBox":[true,2,3,4],"highlightBox":{"x":400}}]"#
        let rows = try TutorWritingAnswer.decode(response)
        XCTAssertEqual(rows.map(\.answer),["A","B"])
        let row = try XCTUnwrap(rows.first)
        XCTAssertNil(row.highlightBox)
        XCTAssertNil(rows.last?.choiceBox)
        XCTAssertNil(rows.last?.highlightBox)
        let area = CGRect(x:0,y:0,width:600,height:800)
        let option = CGRect(x:120,y:144,width:15,height:16)
        let image = UIGraphicsImageRenderer(size:area.size).image { c in
            UIColor.white.setFill()
            c.fill(area)
            UIColor.black.setFill()
            c.fill(option)
        }
        let mask = try TutorPaperMask(XCTUnwrap(image.cgImage))
        let leaf = TutorWritingLeaf(source:nil,page:0,number:4,area:area)
        for key in ["A. unchanged","A.","B"] {
            let page = TutorWritingPage(image:"",mask:mask,anchors:[key:[option]],
                numbers:["14":CGRect(x:54,y:80,width:15,height:16),"15":CGRect(x:54,y:256,width:15,height:16)])
            var layout = TutorWritingLayout(leaf:leaf,paper:page,scene:Board(),style:TutorNotebookStyle())
            let result = try layout.prepare(row,brief:false,hints:false,placement:.belowNumber,
                                            ink:.init(pencil:true,circle:true,highlight:true))
            XCTAssertTrue(result.ink.contains { $0.ink.inkType == .pencil })
            XCTAssertEqual(result.ink.contains { $0.ink.inkType == .monoline || $0.ink.inkType == .pen },key != "B")
            XCTAssertFalse(result.ink.contains { $0.ink.inkType == .marker })
            XCTAssertTrue(result.blocks.contains { $0.text.contains("计入其他收入") })
        }
    }
}

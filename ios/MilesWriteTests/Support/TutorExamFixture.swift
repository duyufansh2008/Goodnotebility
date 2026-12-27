import UIKit
@testable import MilesWrite

/// Synthetic scanned paper. Page 1 is a cover, pages 2–7 contain 30
/// multiple-choice questions and the remaining pages have written answers.
enum TutorExamFixture {
    static let pencilRequest = "帮我把这张 PDF 所有的呢卷子里面所有的答案都给我用铅笔写在题号下面，然后在每段题下面呢去给我来一段小小的讲解吧，要中文的讲解，然后呢就是大概讲一下这道题为什么选这个包括怎么判断 然后做一些笔记吧，题上面你也可以做一些荧光笔的圈划什么的。"
    static let question = "你看他整个 PDF，你把每道题都给我一个答案把选项写带题后正下方并且在题目的右下方写上每道题的呢解析简短的解析。"

    static func questions(on page: Int) -> [Int] {
        if page == 1 { return [] }
        if page > 7 { return [page + 23] }
        let start = 1 + (page - 2) * 5
        return Array(start..<(start + 5))
    }

    static func rows(_ page: Int) -> [[String: Any]] {
        questions(on: page).enumerated().map { index, id in
            let y = 44 + 181 * index
            let answer = id > 30 ? "Net profit increases" : (id == 15 ? "D" : "A")
            var row: [String:Any] = ["id":id, "quote":id, "target":[110,y,35,22], "answer":answer,
                    "reason":"利息计入其他收入", "answerSpace":[188,y+125,100,49],
                    "space":[560,y+103,354,60]]
            // Questions 14/15 already have blue choices and 14 has a highlighted stem.
            if id <= 30 && id != 14 && id != 15 { row["choiceBox"] = [173,y+44,23,17] }
            if id != 14 { row["highlightBox"] = [352,y+1,153,15] }
            return row
        }
    }

    @MainActor static func notebook() -> Board {
        var scene = Board.notebook()
        var pages = NotePages()
        pages.sheets = (0..<11).map { _ in NotePages.Sheet() }
        scene.pages = pages
        scene.zoom = 1.56
        scene.center = CGPoint(x:pages.frame(3).midX,y:pages.frame(3).maxY-255)
        let bounds = pages.frame(0)
        scene.blocks = (1...11).map { page in
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let scan = UIGraphicsImageRenderer(bounds:bounds,format:format).image { c in
                UIColor(white:0.91,alpha:1).setFill()
                c.fill(bounds)
                func printLine(_ text:String, _ x:CGFloat, _ y:CGFloat) {
                    (text as NSString).draw(at:CGPoint(x:x,y:y),withAttributes:[
                        .font:UIFont.systemFont(ofSize:15,weight:.medium),.foregroundColor:UIColor.black])
                }
                printLine("Accounting   /   Practice paper     \(page)",80,14)
                for (i,id) in questions(on:page).enumerated() {
                    let y = CGFloat(44+i*181)*bounds.height/1000
                    if id == 14 {
                        UIColor.yellow.setFill()
                        c.fill(CGRect(x:221,y:y,width:129,height:19))
                    }
                    printLine("\(id).",85,y)
                    printLine("What effect does interest income have on profit?",133,y)
                    if id <= 30 {
                        printLine("Gross profit                 Net profit",178,y+25)
                        for (j,letter) in ["A","B","C","D"].enumerated() {
                            let line = y + 48 + CGFloat(j)*21
                            let gross = j < 2 ? "unchanged" : "increases"
                            let net = j % 2 == 0 ? "increases" : "unchanged"
                            printLine(letter+".",134,line)
                            printLine(gross,178,line)
                            printLine(net,314,line)
                            if (id == 14 && j == 0) || (id == 15 && j == 3) {
                                UIColor.systemBlue.setStroke()
                                UIBezierPath(ovalIn:CGRect(x:125,y:line-1,width:31,height:21)).stroke()
                            }
                        }
                    }
                }
            }
            let bytes = UIGraphicsPDFRenderer(bounds:bounds).pdfData { c in
                c.beginPage()
                scan.draw(in:bounds)
            }
            return BoardBlock(kind:.pdf,title:"Accounting.pdf · \(page)",frame:pages.frame(page-1),
                              data:bytes,pdfSizes:[bounds.size])
        }
        return scene
    }
}

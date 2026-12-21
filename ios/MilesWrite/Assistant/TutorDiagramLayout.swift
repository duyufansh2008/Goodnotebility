import PencilKit
import UIKit

/// Diagram labels remain editable text. The connectors are real pen strokes.
struct TutorDiagramLayout {
    let step: TutorStep
    let labels: [String]
    var values = [Double]()
    let size: CGSize

    init(_ step: TutorStep) throws {
        self.step = step
        if step.action == .chart {
            guard let pairs = try JSONSerialization.jsonObject(with:Data(step.value.utf8)) as? [[Any]] else { throw TutorError() }
            var names = [String]()
            for pair in pairs {
                guard pair.count == 2, let name = pair[0] as? String, let value = pair[1] as? NSNumber,
                      CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite, abs(value.doubleValue) < 1e12 else { throw TutorError() }
                names.append(name + "  " + value.stringValue)
                values.append(value.doubleValue)
            }
            labels = names
        } else { labels = step.value.split(separator:"\n").map { String($0).tutorTrim } }
        guard (2...12).contains(labels.count), labels.allSatisfy({ !$0.isEmpty && $0.count <= 42 }) else {
            throw TutorError("示意图请使用 2 至 12 个短标签。", table: "Assistant")
        }
        size = CGSize(width:540,height:CGFloat(labels.count)*80)
    }

    func render(in box: CGRect) throws -> (blocks:[BoardBlock],lines:[[CGPoint]]) {
        guard box.width >= 240, box.height >= CGFloat(labels.count)*36 else { throw TutorError() }
        var blocks = [BoardBlock](), lines = [[CGPoint]]()
        let stride = box.height/CGFloat(labels.count)
        func label(_ title: String, x: CGFloat, y: CGFloat, width: CGFloat) throws {
            var block = try Tutor.textBlock(title)
            block.frame = CGRect(x:x,y:y-stride*0.38,width:width,height:stride*0.76)
            block.size = min(19,max(12,stride*0.24))
            if step.color != "auto" { block.color = step.color }
            blocks.append(block)
        }
        func point(_ x: CGFloat,_ y: CGFloat) -> CGPoint { CGPoint(x:box.minX + x*box.width,y:y) }
        let peak = max(0,values.max() ?? 0), low = min(0,values.min() ?? 0)
        let scale = 0.56 / max(peak-low,0.000000001)
        for (i,title) in labels.enumerated() {
            let y = box.minY + (CGFloat(i)+0.5)*stride
            switch step.action {
            case .mindmap:
                if i == 0 { try label(title,x:box.minX,y:box.midY,width:box.width*0.34) }
                else {
                    let level = y-stride/2
                    try label(title,x:box.midX,y:level,width:box.width/2)
                    lines.append([point(0.34,box.midY),point(0.42,box.midY),point(0.42,level),point(0.49,level)])
                }
            case .timeline:
                try label(title,x:point(0.14,y).x,y:y,width:box.width*0.86)
                lines.append([point(0.04,y),point(0.12,y)])
                if i > 0 { lines.append([point(0.06,y-stride),point(0.06,y)]) }
            case .chart:
                let start = 0.42-low*scale, end = start + values[i]*scale
                try label(title,x:box.minX,y:y,width:box.width*0.4)
                lines.append([point(start,y-stride/2),point(start,y+stride/2)])
                if values[i] != 0 {
                    lines.append([point(start,y-12),point(end,y-12),point(end,y+12),point(start,y+12)])
                }
            default:
                try label(title,x:point(0.08,y).x,y:y,width:box.width*0.9)
                if i > 0 {
                    lines.append([point(0.04,y-stride),point(0.04,y)])
                    lines.append([point(0.02,y-10),point(0.04,y),point(0.06,y-10)])
                }
            }
        }
        return (blocks,lines)
    }
}

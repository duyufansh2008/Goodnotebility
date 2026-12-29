import PencilKit
import UIKit

/// One nib per operation. The student's active tool, pressure samples, original
/// colors and recording timestamps are never repurposed for generated ink.
struct TutorNib {
    typealias Line = [CGPoint]
    let step: TutorStep
    let tint: UIColor
    let type: PKInkingTool.InkType
    let thickness: CGFloat
    init(_ step: TutorStep, height: CGFloat, accent: String) throws {
        guard step.valid else { throw TutorError() }
        self.step = step
        let mark = step.action == .highlight || step.brush == "marker"
        let writing = step.action == .handwriting
        let brush = step.brush == "auto" ? (writing ? "pencil" : step.action == .circle ? "fountain" : "monoline") : step.brush
        type = mark ? .marker : brush == "pencil" ? .pencil : brush == "fountain" ? .fountainPen : .monoline
        let color = mark ? "#FFD60A" : writing ? "#202020" : accent
        guard let ink = (step.color == "auto" ? color : step.color).tutorColor else { throw TutorError() }
        tint = ink
        let width = step.width > 0 ? CGFloat(step.width) : mark ? height * 0.83 : type == .pencil ? 2.4 : 2.1
        thickness = min(mark ? 48 : 18, max(mark ? 3 : 0.6, width))
    }

    func stroke(_ line: Line, date: Date, markerOpacity: CGFloat = 0.42) throws -> PKStroke {
        guard (2...768).contains(line.count), line.allSatisfy({ abs($0.x) < 1e8 && abs($0.y) < 1e8 }) else { throw TutorError() }
        var samples = [PKStrokePoint]()
        for (i, point) in line.enumerated() {
            let t = CGFloat(i) / CGFloat(line.count - 1)
            let tip: CGFloat = type == .fountainPen ? 0.64 + 0.48 * sin(t * .pi) : 1
            let size = CGSize(width: thickness * tip, height: thickness * tip)
            for _ in 0..<(line.count <= 16 ? 3 : 1) {
                samples.append(PKStrokePoint(location: point, timeOffset: Double(samples.count) / 160,
                    size: size, opacity: type == .marker ? markerOpacity : 1, force: min(tip,1), azimuth: .pi / 5, altitude: .pi / 2))
            }
        }
        return PKStroke(ink: PKInk(type, color: tint), path: PKStrokePath(controlPoints: samples, creationDate: date))
    }

    func lines(_ b: CGRect, alphabet: [String:[[CGPoint]]]) throws -> [Line] {
        guard b.width >= 0.5, b.height >= 0.5, b.width <= 12000, b.height <= 12000 else { throw TutorError() }
        func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: b.minX + b.width*u, y: b.minY + b.height*v) }
        switch step.action {
        case .highlight:
            return [[p(0,0.5),p(1,0.5)]]
        case .circle:
            return [(0...64).map { i in
                let a = CGFloat(i) * .pi / 32
                return p(0.5 + 0.55*cos(a), 0.5 + 0.57*sin(a))
            }]
        case .rectangle: return [[p(0,0),p(1,0),p(1,1),p(0,1),p(0,0)]]
        case .triangle: return [[p(0,1),p(0.5,0),p(1,1),p(0,1)]]
        case .brace: return [[p(1,0),p(0.4,0),p(0.5,0.43),p(0,0.5),p(0.5,0.57),p(0.4,1),p(1,1)]]
        case .wave:
            let n = min(512, max(12,Int(b.width / 2)))
            return [(0...n).map { i in CGPoint(x:b.minX + b.width * CGFloat(i) / CGFloat(n),y:b.maxY + 3 + sin(CGFloat(i))*2) }]
        case .dash:
            let n = max(1, min(96, Int(b.width/12)))
            return (0..<n).map { i in [p(CGFloat(i)/CGFloat(n),1),p((CGFloat(i)+0.65)/CGFloat(n),1)] }
        case .underline, .double:
            let ys: [CGFloat] = step.action == .double ? [2, 5 + thickness] : [2]
            return ys.map { y in [CGPoint(x:b.minX,y:b.maxY+y),CGPoint(x:b.maxX,y:b.maxY+y)] }
        case .path, .line, .arrow:
            var pts = [p(0,0.5),p(1,0.5)]
            if !step.value.isEmpty && step.value.hasPrefix("[") || step.action == .path {
                let pairs = try JSONDecoder().decode([[Double]].self, from: Data(step.value.utf8))
                guard (2...128).contains(pairs.count) else { throw TutorError() }
                pts = try pairs.map { pair in
                    guard pair.count == 2, pair.allSatisfy({ (0...1000).contains($0) }) else { throw TutorError() }
                    return p(pair[0]/1000,pair[1]/1000)
                }
            }
            guard step.action == .arrow, let end = pts.last else { return [pts] }
            let start = pts[pts.count-2]
            let angle = atan2(end.y-start.y,end.x-start.x)
            let len = min(18,max(4,hypot(end.y-start.y,end.x-start.x)*0.22))
            func tip(_ a: CGFloat) -> CGPoint { CGPoint(x:end.x-len*cos(a),y:end.y-len*sin(a)) }
            return [pts,[tip(angle-0.48),end,tip(angle+0.48)]]
        case .handwriting: return try Self.write(step.value, in:b, alphabet:alphabet)
        default: throw TutorError()
        }
    }

    // Compact single-line pen paths on a 5 by 7 grid. Each pair is a point.
    static let strokes: [Character:String] = [
        "0":"103041451606050110","1":"02102026 0646","2":"01103041420646","3":"004023334445361605",
        "4":"300454 3036","5":"400003234445361606","6":"403001052645442302","7":"004016","8":"1030413203110110 133344453616050413",
        "9":"46364130000102133342","+" : "032343 2125","-":"0343","=":"0242 0444","/":"4006","×":"0145 0541","÷":"0343 2021 2526",
        ".":"2526",",":"2517",":":"2122 2425","(":"30111436",")":"10313416","[":"30000636","]":"10404616","^":"032043",
        "√":"03031640","π":"0141 1106 313646","²":"0010210313","<":"410345",">":"014305","|":"2026","!":"2024 2526","?":"011030412324 2526",
        "%":"4006 011020211201 354445463635","$":"413111020313334445351505 2026",
        "≈":"0312233342 0514253544","±":"022242 2024 0646",
        "a":"4212030516364246","b":"000603123243453606","c":"421203051646","d":"4004102606454212","e":"0444311203153645",
        "f":"40302216 0333","g":"421203051636424715","h":"00060312324346","i":"2021 2326","j":"3031 333607","k":"0006 420446",
        "l":"10202636","m":"0602132623324346","n":"06020312324346","o":"421203051636454342","p":"0702123243451605","q":"4742120305163645",
        "r":"0602032242","s":"42120324453606","t":"20253646 0242","u":"02051636454246","v":"022642","w":"0216233642","x":"0246 4206","y":"0225421707","z":"02420646",
        "A":"062046 1434","B":"060030412343453606 0323","C":"411001051646","D":"06002041452606","E":"40000646 0333",
        "F":"400006 0333","G":"411001051636454323","H":"0006 4046 0343","I":"0040 2026 0646","J":"004045361605","K":"0006 400346",
        "L":"000646","M":"0600234046","N":"06004640","O":"103041453616050110","P":"06003041433303","Q":"103041453616050110 2447",
        "R":"06003041433303 2346","S":"411001023344453606","T":"0040 2026","U":"000516364540","V":"002640","W":"0016233640",
        "X":"0046 4006","Y":"002340 2326","Z":"00400646","一":"0343","二":"1141 0545","三":"0141 1333 0646","十":"0242 2026",
        "大":"0242 202306 2346","小":"202616 1305 3345","人":"202306 2346","上":"2026 2343 0646","下":"0040 2026 2244",
        "正":"0040 2026 2343 1316 0646","中":"0141450501 2026","分":"1002 3042 13333626 131506","力":"02424636 201306"
    ]
    static func write(_ text: String, in b: CGRect, alphabet: [String:[Line]]) throws -> [Line] {
        let chars = Array(text.replacingOccurrences(of:"−",with:"-").replacingOccurrences(of:"*",with:"×"))
        guard (1...96).contains(chars.count) else { throw TutorError("请缩短手写内容，或改用文字框。", table: "Assistant") }
        let unit = min(b.height / 9, b.width / CGFloat(chars.count * 6))
        guard unit >= 1.5 else { throw TutorError("请缩短手写内容，或改用文字框。", table: "Assistant") }
        var result = [Line]()
        for (i,c) in chars.enumerated() where c != " " {
            let offset = b.minX + CGFloat(i * 6) * unit
            let lines: [Line]
            if let personal = alphabet[String(c)] { lines = personal }
            else if let glyph = strokes[c] {
                lines = glyph.split(separator:" ").map { path in
                    let numbers = path.compactMap(\.wholeNumberValue)
                    return stride(from:0,to:numbers.count - 1,by:2).map { j in
                        CGPoint(x:CGFloat(numbers[j])/5, y:CGFloat(numbers[j+1])/7)
                    }
                }
            } else { throw TutorError("该字符没有书写样本，已保留可编辑文字。", table: "Assistant") }
            for path in lines {
                result.append(path.map { v in
                    CGPoint(x:offset + (5*v.x + 0.6*(1-v.y))*unit,y:b.minY+(1+7*v.y)*unit)
                })
            }
        }
        guard !result.isEmpty else { throw TutorError() }
        return result
    }
}

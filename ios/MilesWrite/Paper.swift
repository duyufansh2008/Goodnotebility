import SwiftUI
import PencilKit

enum Paper: String, Codable, CaseIterable {
    case plain = "白纸", lined = "横线", grid = "方格", dots = "点阵", warm = "护眼纸", dark = "深色纸"
    var background: UIColor {
        switch self {
        case .dark: return UIColor(white: 0.115, alpha: 1)
        case .warm: return UIColor(red: 1, green: 0.973, blue: 0.90, alpha: 1)
        default: return UIColor(red: 0.976, green: 0.977, blue: 0.969, alpha: 1)
        }
    }
}

struct ToolSettings: Codable {
    var pen: CGFloat = 2.5
    var marker: CGFloat = 18
    var eraser: CGFloat = 26
    var penColor = "#151716"
    var markerColor = "#F4CB37"
    var angle: CGFloat = 30
    var style = "钢笔"
    var byStroke = false
    var valid: Bool {
        (0.6...18).contains(pen) && (3...48).contains(marker) && (4...80).contains(eraser)
            && (0...180).contains(angle) && [penColor, markerColor].allSatisfy {
                $0.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil
            }
    }
    func width(_ item: Instrument) -> CGFloat {
        switch item {
        case .marker: return marker
        case .eraser: return eraser
        default: return pen
        }
    }
    func color(_ item: Instrument, on paper: Paper) -> UIColor {
        let hex = item == .marker ? markerColor : penColor
        return paper == .dark && hex == "#151716" ? .white : UIColor(inkHex: hex)
    }
    func tool(_ item: Instrument, on paper: Paper) -> PKTool {
        switch item {
        case .lasso, .move: return PKLassoTool()
        case .eraser: return byStroke ? PKEraserTool(.vector) : PKEraserTool(.bitmap, width: eraser)
        case .pen, .marker:
            var type: PKInkingTool.InkType = .pen
            switch style {
            case "铅笔": type = .pencil
            case "单线": type = .monoline
            case "毛笔": type = .fountainPen
            case "蜡笔": type = .crayon
            case "芦苇笔": if #available(iOS 26, *) { type = .reed }
            case "水彩": if #available(iOS 26, *) { type = .watercolor }
            default: break
            }
            if item == .marker { type = .marker }
            let range = type.validWidthRange
            let width = min(max(range.lowerBound, width(item)), range.upperBound)
            var pen = PKInkingTool(type, color: color(item, on: paper), width: width)
            if #available(iOS 26, *) { pen.azimuth = angle * .pi / 180 }
            return pen
        }
    }
}

extension UIColor {
    convenience init(inkHex: String) {
        let value = UInt64(inkHex.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    var inkHex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

final class PaperView: UIView {
    var paper = Paper.plain {
        didSet { backgroundColor = paper.background; setNeedsDisplay() }
    }
    private var origin = CGPoint.zero
    private var zoom: CGFloat = 1
    func position(_ canvas: PKCanvasView) {
        guard paper == .dots || paper == .grid || paper == .lined else { return }
        origin = canvas.contentOffset
        zoom = canvas.zoomScale
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),
              paper == .dots || paper == .grid || paper == .lined else { return }
        var step = 28 * zoom
        while step < 12 { step *= 2 }
        let xs = stride(from: -origin.x.truncatingRemainder(dividingBy: step), through: bounds.width, by: step)
        let ys = stride(from: -origin.y.truncatingRemainder(dividingBy: step), through: bounds.height, by: step)
        let ink = UIColor(red: 0.33, green: 0.47, blue: 0.69, alpha: paper == .dots ? 0.40 : 0.22)
        context.setStrokeColor(ink.cgColor)
        context.setFillColor(ink.cgColor)
        context.setLineWidth(0.6)
        if paper == .dots {
            for x in xs {
                for y in ys { context.fillEllipse(in: CGRect(x: x-1, y: y-1, width: 2, height: 2)) }
            }
            return
        }
        if paper == .grid {
            for x in xs { context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x, y: bounds.height)) }
        }
        for y in ys { context.move(to: CGPoint(x: 0, y: y)); context.addLine(to: CGPoint(x: bounds.width, y: y)) }
        context.strokePath()
    }
}

@MainActor
final class FrameMonitor: NSObject {
    private var link: CADisplayLink?
    private var start: TimeInterval = 0
    private var frames = 0
    private(set) var fps = 0
    private(set) var worst: TimeInterval = 0
    private var previous: TimeInterval = 0
    private var activity: TimeInterval = 0
    var enabled = false { didSet { if !enabled { stop() } } }

    func tick(lowPower: Bool) {
        guard enabled else { return }
        activity = CACurrentMediaTime()
        guard link == nil else { return }
        let driver = CADisplayLink(target: self, selector: #selector(frame))
        let maxHz = Float(min(lowPower ? 60 : 120, UIScreen.main.maximumFramesPerSecond))
        driver.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maxHz), maximum: maxHz, preferred: maxHz)
        driver.add(to: .main, forMode: .common)
        link = driver
        previous = 0
        start = 0
        frames = 0
    }

    @objc private func frame(_ driver: CADisplayLink) {
        if driver.timestamp - activity > 0.2 { stop(); return }
        if previous > 0 {
            worst = max(worst, driver.timestamp - previous)
            frames += 1
            let elapsed = driver.timestamp - start
            if elapsed > 0 { fps = Int((Double(frames) / elapsed).rounded()) }
        } else { start = driver.timestamp }
        previous = driver.timestamp
    }
    func stop() { link?.invalidate(); link = nil }
}

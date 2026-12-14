import SwiftUI
import PencilKit

struct Paper: Codable, Hashable, CaseIterable {
    enum Pattern: String, CaseIterable, Codable {
        case dots = "点", lines = "线", blank = "空白", grid = "方格"
    }

    enum Tone: String, CaseIterable, Codable {
        case auto = "跟随外观", white = "白色", black = "黑色", cream = "奶黄护眼色"
    }

    let pattern: Pattern
    let tone: Tone

    // Keep the original six names for files saved before the two options were independent.
    static let plain = Paper(pattern: .blank, tone: .white)
    static let lined = Paper(pattern: .lines, tone: .auto)
    static let grid = Paper(pattern: .grid, tone: .auto)
    static let dots = Paper(pattern: .dots, tone: .auto)
    static let warm = Paper(pattern: .blank, tone: .cream)
    static let dark = Paper(pattern: .blank, tone: .black)
    static let allCases: [Paper] = [.plain, .lined, .grid, .dots, .warm, .dark]
    private static let names = ["白纸", "横线", "方格", "点阵", "护眼纸", "深色纸"]
    var rawValue: String {
        if let index = Self.allCases.firstIndex(of: self) { return Self.names[index] }
        return pattern.rawValue + " · " + tone.rawValue
    }

    init(pattern: Pattern, tone: Tone) {
        self.pattern = pattern
        self.tone = tone
    }

    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self),
           let index = Self.names.firstIndex(of: name) {
            self = Self.allCases[index]
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pattern = try container.decode(Pattern.self, forKey: .pattern)
        tone = try container.decode(Tone.self, forKey: .tone)
    }

    private enum CodingKeys: String, CodingKey { case pattern, tone }

    func encode(to encoder: Encoder) throws {
        if let index = Self.allCases.firstIndex(of: self) {
            var container = encoder.singleValueContainer()
            try container.encode(Self.names[index])
        } else {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(pattern, forKey: .pattern)
            try container.encode(tone, forKey: .tone)
        }
    }

    static func appearanceScheme(_ name: String) -> ColorScheme? {
        switch name {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var background: UIColor { palette(day: "#f6f7f9", white: "#ffffff", night: "#252528", cream: "#fbf0d1") }
    var marks: UIColor { palette(day: "#c9cdd3", white: "#c6cbd3", night: "#47484d", cream: "#cabe9f") }
    var foreground: UIColor { palette(day: "#151716", white: "#151716", night: "#f5f7fc", cream: "#151716") }

    private func palette(day: String, white: String, night: String, cream: String) -> UIColor {
        switch tone {
        case .white: return UIColor(inkHex: white)
        case .black: return UIColor(inkHex: night)
        case .cream: return UIColor(inkHex: cream)
        case .auto:
            let light = UIColor(inkHex: day)
            let dark = UIColor(inkHex: night)
            return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        }
    }
}

struct ToolSettings: Codable {
    var pen: CGFloat = 3
    var marker: CGFloat = 15
    var eraser: CGFloat = 26
    var penColor = "#000000"
    var markerColor = "#f1d53c"
    var angle: CGFloat = 35
    var style = "铅笔"
    var textSize: CGFloat? = 20
    var textColor: String? = "#282828"
    var lastTool: String? = "pencil"
    var selectedPDF: String?
    var byStroke = false
    var valid: Bool {
        (0.6...18).contains(pen) && (3...48).contains(marker) && (4...80).contains(eraser)
            && (0...180).contains(angle) && (10...72).contains(textSize ?? 20)
            && ["pencil", "marker", "eraser", "text"].contains(lastTool ?? "pencil")
            && (selectedPDF ?? "").range(of: "^[a-zA-Z0-9_-]{0,96}$", options: .regularExpression) != nil
            && [penColor, markerColor, textColor ?? "#282828"].allSatisfy {
                $0.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil
            }
    }
    func width(_ item: Instrument) -> CGFloat {
        switch item {
        case .marker: return marker
        case .eraser: return eraser
        case .text: return textSize ?? 20
        default: return pen
        }
    }
    func color(_ item: Instrument, on paper: Paper) -> UIColor {
        let hex = item == .marker ? markerColor : (item == .text ? (textColor ?? "#282828") : penColor)
        if hex == "#000000" || hex == "#151716" {
            let black = UIColor(inkHex: hex)
            if paper.tone == .black { return .white }
            if paper.tone == .auto { return UIColor { $0.userInterfaceStyle == .dark ? .white : black } }
        }
        return UIColor(inkHex: hex)
    }
    func tool(_ item: Instrument, on paper: Paper) -> PKTool {
        switch item {
        case .lasso, .move, .text: return PKLassoTool()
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
    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PaperView, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError("No storyboard") }

    private var origin = CGPoint.zero
    private var zoom: CGFloat = 1
    func position(_ canvas: PKCanvasView) {
        guard paper.pattern != .blank, Board.magnification.contains(canvas.zoomScale),
              canvas.contentOffset.x.isFinite, canvas.contentOffset.y.isFinite else { return }
        origin = canvas.contentOffset
        zoom = canvas.zoomScale
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(),
              paper.pattern != .blank else { return }
        var step = 24 * zoom
        while step < 12 { step *= 2 }
        let offset = paper.pattern == .dots ? step / 2 : 0
        let xs = stride(from: offset - origin.x.truncatingRemainder(dividingBy: step), through: bounds.width, by: step)
        let ys = stride(from: offset - origin.y.truncatingRemainder(dividingBy: step), through: bounds.height, by: step)
        let ink = paper.marks.resolvedColor(with: traitCollection)
        context.setStrokeColor(ink.cgColor)
        context.setFillColor(ink.cgColor)
        context.setLineWidth(1.1)
        if paper.pattern == .dots {
            for x in xs {
                for y in ys { context.fillEllipse(in: CGRect(x: x-1, y: y-1, width: 2, height: 2)) }
            }
            return
        }
        if paper.pattern == .grid {
            for x in xs { context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x, y: bounds.height)) }
        }
        for y in ys { context.move(to: CGPoint(x: 0, y: y)); context.addLine(to: CGPoint(x: bounds.width, y: y)) }
        context.strokePath()
    }
}

@MainActor
final class FrameMonitor: NSObject {
    weak var screen: UIScreen?
    private var link: CADisplayLink?
    private var start: TimeInterval = 0
    private var frames = 0
    private(set) var fps = 0
    private(set) var worst: TimeInterval = 0
    // Fixed-size ring of real display callback intervals during canvas activity.
    private(set) var intervals: [TimeInterval] = []
    private(set) var inputSamples = [TimeInterval]()
    private var inputSlot = 0
    private(set) var displayHz = 0
    private(set) var targetHz = 0

    func recordInput(_ elapsed: TimeInterval) {
        guard enabled, elapsed.isFinite, elapsed > 0 else { return }
        if inputSamples.count < 1200 { inputSamples.append(elapsed) }
        else {
            inputSamples[inputSlot] = elapsed
            inputSlot = (inputSlot + 1) % inputSamples.count
        }
    }

    var recentIntervals: [TimeInterval] {
        Self.tail(intervals, next: slot)
    }

    static func tail(_ values: [TimeInterval], next: Int) -> [TimeInterval] {
        let n = min(60, values.count)
        guard n > 0 else { return [] }
        return (0..<n).map { values[(next + values.count - n + $0) % values.count] }
    }

    enum Activity: String, CaseIterable { case writing = "书写", pan = "平移", zoom = "缩放" }
    private var actions = [Activity]()
    private var action = Activity.writing
    func history(for action: Activity) -> [TimeInterval] {
        zip(intervals, actions).compactMap { $0.1 == action ? $0.0 : nil }
    }
    struct Bin { let label: String; let count: Int }
    var distribution: [Bin] {
        let labels = ["≤ 9 ms", "9–17 ms", "17–34 ms", "34–67 ms", "> 67 ms"]
        let limits = [0.009, 0.017, 0.034, 0.067]
        var counts = Array(repeating: 0, count: labels.count)
        for value in intervals { counts[limits.firstIndex { value <= $0 } ?? limits.count] += 1 }
        return labels.indices.map { Bin(label: labels[$0], count: counts[$0]) }
    }
    var summary: String {
        let counts = distribution.map { "\($0.label)  \($0.count)" }
        let statistics = Activity.allCases.compactMap { mode -> String? in
            let series = history(for: mode).sorted()
            guard !series.isEmpty else { return nil }
            let p95 = series[max(0, Int(ceil(Double(series.count) * 0.95)) - 1)]
            let name = NSLocalizedString(mode.rawValue, tableName: "Settings", comment: "")
            return name + String(format: " · %d · P95 %.2f ms", series.count, p95 * 1000)
        }
        return (["Goodnotebility · CADisplayLink"] + statistics + counts).joined(separator: "\n")
    }

    private var slot = 0
    func reset() {
        stop()
        intervals.removeAll(keepingCapacity: true)
        slot = 0
        inputSlot = 0
        inputSamples.removeAll(keepingCapacity: true)
        targetHz = 0
        actions.removeAll(keepingCapacity: true)
        fps = 0
        worst = 0
    }

    private var previous: TimeInterval = 0
    private var activity: TimeInterval = 0
    var enabled = false { didSet { if !enabled { stop() } } }

    func tick(lowPower: Bool, action: Activity = .writing) {
        guard enabled else { return }
        self.action = action
        activity = CACurrentMediaTime()
        guard link == nil else { return }
        let driver = CADisplayLink(target: self, selector: #selector(frame))
        displayHz = screen?.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        targetHz = min(lowPower || ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 120, displayHz)
        let maxHz = Float(targetHz)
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
            let interval = driver.timestamp - previous
            if intervals.count < 1200 {
                intervals.append(interval)
                actions.append(action)
            } else {
                intervals[slot] = interval
                actions[slot] = action
                slot = (slot + 1) % intervals.count
            }
            worst = max(worst, interval)
            frames += 1
            let elapsed = driver.timestamp - start
            if elapsed > 0 { fps = Int((Double(frames) / elapsed).rounded()) }
        } else { start = driver.timestamp }
        previous = driver.timestamp
    }
    func stop() { link?.invalidate(); link = nil }
}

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

    func isDark(in traits: UITraitCollection) -> Bool {
        tone == .black || (tone == .auto && traits.userInterfaceStyle == .dark)
    }

    // A fixed source color survives PKDrawing serialization and changes of paper.
    // Include the original near-black pen, without inverting gray or chromatic ink.
    static func displayInk(_ source: UIColor, dark: Bool) -> UIColor {
        let base = source.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        guard dark else { return base }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard base.getRed(&r, green: &g, blue: &b, alpha: &a) else { return base }
        return InkModel.isBlack(red: r, green: g, blue: b) ? UIColor(white: 1, alpha: a) : base
    }

    static func displayDrawing(_ source: PKDrawing, dark: Bool,
                               original: (Date, PKInk) -> Void = { _, _ in }) -> PKDrawing {
        guard dark else { return source }
        var strokes = source.strokes
        for i in strokes.indices {
            let ink = strokes[i].ink
            let color = Paper.displayInk(ink.color, dark: true)
            guard !color.isEqual(ink.color) else { continue }
            original(strokes[i].path.creationDate, ink)
            strokes[i].ink = PKInk(ink.inkType, color: color)
        }
        return PKDrawing(strokes: strokes)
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
    func baseColor(_ item: Instrument) -> UIColor {
        let hex = item == .marker ? markerColor : (item == .text ? (textColor ?? "#282828") : penColor)
        return UIColor(inkHex: hex)
    }
    func color(_ item: Instrument, on paper: Paper) -> UIColor {
        let base = baseColor(item)
        if paper.tone == .auto {
            return UIColor { Paper.displayInk(base, dark: paper.isDark(in: $0)) }
        }
        return Paper.displayInk(base, dark: paper.tone == .black)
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
        didSet { refreshPaper() }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PaperView, _: UITraitCollection) in
            view.refreshPaper()
        }
    }

    required init?(coder: NSCoder) { fatalError("No storyboard") }

    func refreshPaper() {
        backgroundColor = paper.background.resolvedColor(with: traitCollection)
        setNeedsDisplay()
    }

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
final class FrameMonitor: NSObject, ObservableObject {
    weak var screen: UIScreen? {
        didSet { if oldValue !== screen { configureRate() } }
    }
    private var link: CADisplayLink?
    private var window = FrameRateWindow()
    private var panSpeed = PanSpeed()
    private var slowPan = false
    var onDisplay: ((TimeInterval) -> Void)?
    var driving: Bool { link != nil }
    private(set) var metalSubmissions = 0
    private(set) var callbacks = [TimeInterval]()
    private var callbackSlot = 0
    private var previousCallback: TimeInterval = 0

    func submittedMetalFrame() {
        if enabled { metalSubmissions += 1 }
    }
    @Published private(set) var fps = 0
    private(set) var worst: TimeInterval = 0
    // Intervals between changed frames. Display callbacks are sampled separately.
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

    enum Activity: String, CaseIterable { case writing = "书写", pan = "平移", zoom = "缩放", hover = "悬停" }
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
        callbacks.removeAll(keepingCapacity: true)
        callbackSlot = 0
        metalSubmissions = 0
        inputSlot = 0
        inputSamples.removeAll(keepingCapacity: true)
        targetHz = 0
        actions.removeAll(keepingCapacity: true)
        fps = 0
        worst = 0
    }

    private var previous: TimeInterval = 0
    var enabled = false
    var lowPower = false {
        didSet { if oldValue != lowPower { configureRate() } }
    }
    private var active = true

    func setActive(_ value: Bool) {
        active = value
        if !value { stop() }
    }

    func tick(lowPower: Bool, action: Activity = .writing, distance: CGFloat? = nil) {
        guard active else { return }
        let now = CACurrentMediaTime()
        self.lowPower = lowPower
        let switched = self.action != action
        if switched { panSpeed = PanSpeed() }
        let slow = action == .pan && panSpeed.add(distance: distance ?? .infinity, at: now)
        self.action = action
        if switched || slowPan != slow {
            slowPan = slow
            configureRate()
        }
        window.changed(at: now)
        start()
    }

    // A display link retains its target, even after the board is closed.
    @MainActor private final class Target: NSObject {
        weak var owner: FrameMonitor?
        @objc func step(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.frame(link)
        }
    }

    private func start() {
        guard active, link == nil else { return }
        let target = Target()
        target.owner = self
        let driver = CADisplayLink(target: target, selector: #selector(Target.step(_:)))
        link = driver
        configureRate()
        driver.add(to: .main, forMode: .common)
    }

    private func configureRate() {
        guard let link else { return }
        displayHz = screen?.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        let system = ProcessInfo.processInfo
        let thermal = system.thermalState
        let range = FrameRateWindow.rates(maximum: displayHz,
            limited: lowPower || system.isLowPowerModeEnabled || thermal == .critical,
            hot: thermal == .serious || thermal == .critical, writing: action == .writing, slow: slowPan)
        targetHz = range.preferred
        let prior = link.preferredFrameRateRange
        if prior.minimum != Float(range.min) || prior.maximum != Float(range.max) || prior.preferred != Float(range.preferred) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(range.min), maximum: Float(range.max),
                                                          preferred: Float(range.preferred))
        }
    }

    private func frame(_ driver: CADisplayLink) {
        let updated = window.pending
        let rate = window.record(driver.timestamp)
        if updated { onDisplay?(driver.targetTimestamp - driver.timestamp) }
        if let rate {
            if rate == 0 { stop(); return }
            configureRate()
            if enabled { fps = min(rate, displayHz) }
        }
        // Ignore the empty callbacks between the last change and the idle timeout.
        guard enabled else { previous = 0; previousCallback = 0; return }
        defer { previousCallback = driver.timestamp }
        guard updated else { return }
        let callback = driver.timestamp - previousCallback
        if previousCallback > 0, callback > 0, callback < 0.2 {
            if callbacks.count < 1200 { callbacks.append(callback) }
            else {
                callbacks[callbackSlot] = callback
                callbackSlot = (callbackSlot + 1) % callbacks.count
            }
        }
        if previous > 0, driver.timestamp - previous < 0.2 {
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
        }
        previous = driver.timestamp
    }

    func stop() {
        link?.invalidate()
        link = nil
        previous = 0
        previousCallback = 0
        panSpeed = PanSpeed()
        slowPan = false
        window = FrameRateWindow()
        if fps != 0 { fps = 0 }
    }
}

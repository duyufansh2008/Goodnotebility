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
                               original: (PKStroke) -> Void = { _ in }) -> PKDrawing {
        guard dark else { return source }
        var strokes = source.strokes
        for i in strokes.indices {
            let ink = strokes[i].ink
            let color = Paper.displayInk(ink.color, dark: true)
            guard !color.isEqual(ink.color) else { continue }
            original(strokes[i])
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
    func inkHex(for item: Instrument) -> String {
        item == .marker ? markerColor : (item == .text ? (textColor ?? "#282828") : penColor)
    }
    func baseColor(_ item: Instrument) -> UIColor {
        UIColor(inkHex: inkHex(for: item))
    }
    func color(_ item: Instrument, on paper: Paper) -> UIColor {
        let base = baseColor(item)
        if paper.tone == .auto {
            return UIColor { Paper.displayInk(base, dark: paper.isDark(in: $0)) }
        }
        return Paper.displayInk(base, dark: paper.tone == .black)
    }
    // The toolbar describes the same effective ink as PencilKit, including
    // a compatibility pen kind unavailable on an older iPadOS version.
    var penInkType: PKInkingTool.InkType {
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
        return type
    }

    func tool(_ item: Instrument, on paper: Paper) -> PKTool {
        switch item {
        case .lasso, .move, .text: return PKLassoTool()
        case .eraser: return byStroke ? PKEraserTool(.vector) : PKEraserTool(.bitmap, width: eraser)
        case .pen, .marker:
            let type: PKInkingTool.InkType = item == .marker ? .marker : penInkType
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
    // Let the desk update the paper and ink together from these same traits.
    // The settings preview is a standalone paper view.
    var onStyleChange: (() -> Void)?
    var pages: NotePages? { didSet { refreshPaper() } }
    var paper = Paper.plain {
        didSet { refreshPaper() }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PaperView, _: UITraitCollection) in
            if let update = view.onStyleChange { update() }
            else { view.refreshPaper() }
        }
    }

    required init?(coder: NSCoder) { fatalError("No storyboard") }

    // An explicit override is effective even before a view joins a window.
    // Apply one consistent style to the page, the pattern and the ink.
    var paperTraits: UITraitCollection {
        guard overrideUserInterfaceStyle != .unspecified else { return traitCollection }
        return UITraitCollection(userInterfaceStyle: overrideUserInterfaceStyle)
    }

    func refreshPaper() {
        backgroundColor = pages == nil ? paper.background.resolvedColor(with: paperTraits)
            : UIColor.systemGroupedBackground.resolvedColor(with: paperTraits)
        setNeedsDisplay()
    }

    private var origin = CGPoint.zero
    private var zoom: CGFloat = 1
    func position(_ canvas: PKCanvasView, offset: CGPoint? = nil) {
        let offset = offset ?? canvas.contentOffset
        guard pages != nil || paper.pattern != .blank, Board.magnification.contains(canvas.zoomScale),
              canvas.contentOffset.x.isFinite, canvas.contentOffset.y.isFinite else { return }
        guard origin != offset || zoom != canvas.zoomScale else { return }
        origin = offset
        zoom = canvas.zoomScale
        setNeedsDisplay()
    }

    // Index one period in screen space. Keep the fractional pitch during a
    // pinch and anchor its centre in world coordinates, even left of zero.
    private var patternTile: (paper: Paper, step: CGFloat, scale: CGFloat, style: UIUserInterfaceStyle, image: CGImage)?
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let pages {
            let world = bounds.offsetBy(dx: origin.x, dy: origin.y)
                .applying(CGAffineTransform(scaleX: 1 / zoom, y: 1 / zoom))
            for i in pages.visible(world) {
                let box = pages.frame(i).applying(CGAffineTransform(scaleX: zoom, y: zoom))
                    .offsetBy(dx: -origin.x, dy: -origin.y)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: 1), blur: 4,
                                  color: UIColor.black.withAlphaComponent(0.08).cgColor)
                context.setFillColor(UIColor.white.cgColor)
                context.fill(box)
                context.restoreGState()
                NotePages.paint(Paper(pattern: pages.pattern(i), tone: paper.tone),
                                in: box, context: context, traits: paperTraits)
                context.setStrokeColor(UIColor.separator.withAlphaComponent(0.2).cgColor)
                context.stroke(box, width: 1 / max(1, contentScaleFactor))
            }
            return
        }
        guard paper.pattern != .blank else { return }
        var step = 24 * zoom
        while step < 12 { step *= 2 }
        let scale = max(1, contentScaleFactor)
        let style = paperTraits.userInterfaceStyle
        let size = CGSize(width: step, height: step)
        let half = step / 2
        if patternTile?.paper != paper || patternTile?.step != step ||
            patternTile?.scale != scale || patternTile?.style != style {
            let format = UIGraphicsImageRendererFormat()
            format.scale = ceil(step * scale) / step
            format.preferredRange = .standard
            let ink = paper.marks.resolvedColor(with: paperTraits)
            let tile = UIGraphicsImageRenderer(size: size, format: format).image { output in
                let g = output.cgContext
                if paper.pattern == .dots {
                    g.setFillColor(ink.cgColor)
                    g.fillEllipse(in: CGRect(x: half - 1, y: half - 1, width: 2, height: 2))
                } else {
                    g.setLineWidth(1.1)
                    g.setStrokeColor(ink.cgColor)
                    if paper.pattern == .grid {
                        g.move(to: CGPoint(x: half, y: 0))
                        g.addLine(to: CGPoint(x: half, y: step))
                    }
                    g.move(to: CGPoint(x: 0, y: half))
                    g.addLine(to: CGPoint(x: step, y: half))
                    g.strokePath()
                }
            }
            guard let image = tile.cgImage else { return }
            patternTile = (paper, step, scale, style, image)
        }
        guard let image = patternTile?.image else { return }
        let shift = paper.pattern == .dots ? 0 : -half
        let point = CGPoint(x: shift - origin.x.truncatingRemainder(dividingBy: step),
                            y: shift - origin.y.truncatingRemainder(dividingBy: step))
        context.draw(image, in: CGRect(origin: point, size: size), byTiling: true)
    }
}

@MainActor
final class FrameMonitor: NSObject, ObservableObject {
    weak var screen: UIScreen? {
        didSet { if oldValue !== screen { configureRate() } }
    }
    private var link: CADisplayLink?
    private var idleTask: Task<Void, Never>?
    private var idleDeadline = ContinuousClock.now
    private var isPad = false

    func observePower() {
        isPad = UIDevice.current.userInterfaceIdiom == .pad
        guard isPad else { return }
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(powerChanged), name: name, object: nil)
        }
    }

    @objc nonisolated private func powerChanged() {
        Task { @MainActor [weak self] in self?.configureRate() }
    }

    private var window = FrameRateWindow()
    private var panSpeed = PanSpeed()
    private var slowPan = false
    var onDisplay: ((TimeInterval) -> Void)?
    var driving: Bool { link != nil }
    private(set) var metalSubmissions = 0
    private var presentationLog = TimingSeries()
    private(set) var sampleEpoch = 0
    var presentationSamples: [TimeInterval] { presentationLog.values }
    func presentedMetalFrame(after elapsed: TimeInterval, epoch: Int) {
        guard enabled, epoch == sampleEpoch, elapsed > 0 else { return }
        presentationLog.add(elapsed)
    }
    private var frameLog = TimingSeries()
    private var inputLog = TimingSeries()
    private var callbackLog = TimingSeries()
    private var previousCallback: TimeInterval = 0
    private var updatedFrames = 0
    var changedFrameCount: Int { updatedFrames }
    private var lastCheckpoint: TimeInterval = 0
    private var needsCheckpoint = false
    var callbacks: [TimeInterval] { callbackLog.values }
    var intervals: [TimeInterval] { frameLog.values }
    var inputSamples: [TimeInterval] { inputLog.values }
    var recentIntervals: [TimeInterval] { Self.tail(intervals, next: frameLog.next) }
    static func tail(_ values: [TimeInterval], next: Int) -> [TimeInterval] {
        TimingSeries.tail(values, next: next)
    }

    func submittedMetalFrame() {
        if enabled { metalSubmissions += 1 }
    }
    @Published private(set) var fps = 0
    private(set) var displayHz = 0
    private(set) var targetHz = 0

    func recordInput(_ elapsed: TimeInterval) {
        guard enabled else { return }
        inputLog.add(elapsed)
        needsCheckpoint = true
    }

    private var checkpoint: PerformanceCheckpoint {
        PerformanceCheckpoint(build: PerformanceArchive.build, updatedFrames: updatedFrames,
                              metal: metalSubmissions, frames: frameLog.totals,
                              callbacks: callbackLog.totals, inputs: inputLog.totals)
    }

    private func persistIfNeeded(force: Bool) {
        guard needsCheckpoint else { return }
        let now = CACurrentMediaTime()
        guard force || now - lastCheckpoint >= 10 else { return }
        needsCheckpoint = false
        lastCheckpoint = now
        PerformanceArchive.save(checkpoint)
    }

    var sampleReport: SampleReport {
        SampleReport(current: checkpoint, previous: PerformanceArchive.previous,
                     frames: TimingSummary(intervals), callbacks: TimingSummary(callbacks),
                     inputs: TimingSummary(inputSamples), writing: TimingSummary(history(for: .writing)),
                     pan: TimingSummary(history(for: .pan)), zoom: TimingSummary(history(for: .zoom)),
                     hover: TimingSummary(history(for: .hover)), preferredHz: targetHz)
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

    func reset(clearArchive: Bool = false) {
        needsCheckpoint = false
        stop()
        sampleEpoch &+= 1
        presentationLog = TimingSeries()
        frameLog = TimingSeries()
        inputLog = TimingSeries()
        callbackLog = TimingSeries()
        metalSubmissions = 0
        updatedFrames = 0
        lastCheckpoint = 0
        targetHz = 0
        actions.removeAll(keepingCapacity: true)
        if enabled { prepareSamples() }
        if clearArchive { PerformanceArchive.clear() }
    }

    private func prepareSamples() {
        presentationLog.prepare()
        frameLog.prepare()
        inputLog.prepare()
        callbackLog.prepare()
        actions.reserveCapacity(TimingSeries.capacity)
    }

    private var previous: TimeInterval = 0
    var enabled = false {
        didSet {
            guard oldValue != enabled else { return }
            sampleEpoch &+= 1
            previous = 0
            previousCallback = 0
            if enabled { prepareSamples() }
            else {
                persistIfNeeded(force: true)
                if fps != 0 { fps = 0 }
            }
        }
    }
    var lowPower = false {
        didSet { if oldValue != lowPower { configureRate() } }
    }
    private var active = true

    func setActive(_ value: Bool) {
        active = value
        if !value { stop(); persistIfNeeded(force: true) }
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
            owner.frame(timestamp: link.timestamp, interval: link.targetTimestamp - link.timestamp)
        }
    }

    private func start() {
        guard active else { return }
        if isPad { idleDeadline = .now + .milliseconds(200) }
        if let link {
            if link.isPaused { link.isPaused = false }
            return
        }
        let target = Target()
        target.owner = self
        let driver = CADisplayLink(target: target, selector: #selector(Target.step(_:)))
        link = driver
        configureRate()
        driver.add(to: .main, forMode: .common)
        guard isPad else { return }
        // Reuse the paused driver across a burst of samples. There is no
        // callback to tear it down once paused, so one sleeper owns expiry.
        idleTask = Task { [weak self] in
            defer { driver.invalidate() }
            while let deadline = self?.idleDeadline {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard self?.idleDeadline == deadline else { continue }
                guard let self, self.link === driver else { return }
                // A delayed display callback may still owe the last sample.
                if self.window.pending { self.onDisplay?(1 / Double(max(1, self.targetHz))) }
                guard self.idleDeadline == deadline else { continue }
                self.stop()
                return
            }
        }
    }

    private func configureRate() {
        guard driving else { return }
        displayHz = screen?.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        let system = ProcessInfo.processInfo
        let thermal = system.thermalState
        let range = FrameRateWindow.rates(maximum: displayHz,
            limited: lowPower || system.isLowPowerModeEnabled || thermal == .critical,
            hot: thermal == .serious || thermal == .critical, writing: action == .writing,
            slow: slowPan || (isPad && (action == .hover || thermal == .fair)), pad: isPad)
        targetHz = range.preferred
        let desired = CAFrameRateRange(minimum: Float(range.min), maximum: Float(range.max),
                                       preferred: Float(range.preferred))
        if let link, link.preferredFrameRateRange != desired { link.preferredFrameRateRange = desired }
    }

    private func frame(timestamp: TimeInterval, interval: TimeInterval) {
        let updated = window.pending
        let rate = window.record(timestamp)
        if updated { onDisplay?(interval) }
        // Only the input path schedules the next callback. A stationary
        // iPad must never keep drawing frames for the diagnostic window.
        if isPad && !window.pending { link?.isPaused = true }
        // A delayed callback can both present pending changes and time out
        // the link. Keep the last long interval before resetting the driver.
        if enabled {
            if updated {
                updatedFrames += 1
                needsCheckpoint = true
                if previousCallback > 0 { callbackLog.add(timestamp - previousCallback) }
                if previous > 0, timestamp > previous {
                    let slot = frameLog.next
                    frameLog.add(timestamp - previous)
                    if actions.count < TimingSeries.capacity { actions.append(action) }
                    else { actions[slot] = action }
                }
                previous = timestamp
            }
            previousCallback = timestamp
        }
        if let rate {
            if rate == 0 { stop(); return }
            configureRate()
            if enabled {
                let published = min(rate, displayHz)
                if fps != published { fps = published }
                persistIfNeeded(force: false)
            }
        }
    }

    func stop() {
        persistIfNeeded(force: false)
        idleTask?.cancel()
        idleTask = nil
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

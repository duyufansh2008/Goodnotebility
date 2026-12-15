import CoreGraphics
import Foundation
import QuartzCore

// The macOS job exercises the production model without UIKit or a simulator.
enum Instrument { case pen, marker, eraser }
struct ToolSettings {
    var style = "铅笔"
    var angle: CGFloat = 35
    func width(_ instrument: Instrument) -> CGFloat { instrument == .marker ? 15 : 3 }
}

@main
enum CanvasChecks {
    @MainActor static func main() throws {
        try checkDiagnostics()
        checkPhotoGroup()
        checkOverviewInk()
        for zoom: CGFloat in [0.125, 0.36, 0.62, 1, 2, 8] {
            let initial = CGSize(width: 8192 * zoom, height: 8192 * zoom)
            let viewport = CGRect(x: initial.width - 160, y: initial.height - 120, width: 1280, height: 960)
            let size = InkLayout.expandedSize(initial, viewport: viewport)
            precondition(size.width > viewport.maxX && size.height > viewport.maxY)
            precondition(InkLayout.expandedSize(size, viewport: viewport) == size)
            precondition(InkLayout.expandedSize(size, viewport: viewport.offsetBy(dx: -900, dy: -900)) == size)
        }
        let normal = FrameRateWindow.rates(maximum: 120, limited: false, hot: false, writing: true)
        let hot = FrameRateWindow.rates(maximum: 120, limited: false, hot: true, writing: true)
        let pan = FrameRateWindow.rates(maximum: 120, limited: false, hot: false, writing: false)
        let saving = FrameRateWindow.rates(maximum: 120, limited: true, hot: false, writing: true)
        precondition(normal == (60, 120, 120) && pan == (30, 120, 120))
        let hotPan = FrameRateWindow.rates(maximum: 120, limited: false, hot: true, writing: false)
        let slow = FrameRateWindow.rates(maximum: 120, limited: false, hot: false, writing: false, slow: true)
        let phone = FrameRateWindow.rates(maximum: 120, limited: false, hot: true, writing: true, pad: false)
        precondition(phone == (60, 120, 120))
        precondition(hot == (60, 60, 60) && saving == (60, 60, 60))
        precondition(hotPan == (30, 60, 60) && slow == (30, 60, 60))
        var speed = PanSpeed()
        precondition(!speed.add(distance: 0, at: 0))
        precondition(speed.add(distance: 8, at: 0.1))
        precondition(speed.add(distance: 27, at: 0.2))
        precondition(!speed.add(distance: 100, at: 0.3))
        precondition(speed.add(distance: 1, at: 0.4))
        precondition(!speed.add(distance: 1, at: 0.8))
        var changes = InkFrameChanges()
        precondition(changes.take() == nil)
        for index in [89, 64, 78, 38, 105] { changes.invalidate(from: index) }
        precondition(changes.take() == 38)
        precondition(changes.take() == nil)
        let diagnostics = SettingsSample(Array(repeating: 1.0 / 120, count: 95) + Array(repeating: 1.0 / 60, count: 5))
        precondition(diagnostics.p95 == 1.0 / 120 && diagnostics.p99 == 1.0 / 60)
        print("Pacing checks passed for slow pan, acceleration, hot input, power limits, corrections and percentiles")
        var window = FrameRateWindow()
        precondition(window.record(0) == 0)
        window.changed(at: 0)
        precondition(window.record(0) == nil)
        var seconds = 0
        for hz in [120, 60, 30, 120] {
            for tick in 1...hz {
                let time = Double(seconds) + Double(tick) / Double(hz)
                window.changed(at: time)
                window.changed(at: time)
                let value = window.record(time)
                if tick == hz || (seconds == 0 && tick == 1) { precondition(value == hz) }
                else { precondition(value == nil) }
            }
            seconds += 1
        }
        precondition(window.record(4.21) == 0)
        // A 120 Hz screen with 60 distinct updates must count only 60.
        for tick in 0...120 {
            let time = 10 + Double(tick) / 120
            if tick.isMultiple(of: 2) { window.changed(at: time) }
            let value = window.record(time)
            if tick == 2 || tick == 120 { precondition(value == 60) }
            else { precondition(value == nil) }
        }
        precondition(window.record(11.21) == 0)
        window.changed(at: 12)
        precondition(window.record(12) == nil)
        precondition(window.record(12.22) == 0)
        precondition(FrameRateWindow.target(maximum: 120, limited: false) == 120)
        precondition(FrameRateWindow.target(maximum: 120, limited: true) == 60)
        precondition(FrameRateWindow.target(maximum: 60, limited: false) == 60)
        for hex in [0x000000, 0x151716, 0x282828, 0xffffff, 0x265ebb, 0xc84549, 0x39805b, 0xf1d53c, 0x885abc] {
            let black = InkModel.isBlack(red: CGFloat(hex >> 16) / 255,
                                         green: CGFloat((hex >> 8) & 255) / 255,
                                         blue: CGFloat(hex & 255) / 255)
            precondition(black == (hex == 0 || hex == 0x151716))
        }
        var count = 0
        for zoom: CGFloat in [0.125, 0.13, 0.22, 0.25, 0.27, 1, 2] {
            checkFirstFrame(zoom)
            for instrument in [Instrument.pen, .marker] {
                for length in [1, 2, 3, 63, 64, 65, 129] {
                    for _ in 0..<10 {
                        var trace = StrokeTrace()
                        var model = InkModel(zoom: zoom, settings: ToolSettings(), instrument: instrument)
                        for i in 0..<length {
                            let sample = InkSample(point: CGPoint(x: 16000 + CGFloat(i) * 2, y: 16000),
                                                   time: Double(i) / 120, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
                            trace.append(sample, estimate: i)
                            trace.predict([sample])
                            model.update(trace.samples, predictions: trace.preview)
                            trace.revise(sample, estimate: i, final: true)
                            model.update(trace.samples, changedFrom: trace.dirtyIndex)
                            trace.acknowledged()
                        }
                        trace.finish()
                        model.update(trace.samples, ending: true)
                        precondition(model.points.count == length && model.predicted.isEmpty && trace.preview.isEmpty)
                        let path = model.path(model.points)
                        precondition(path.contains(model.points[0].point, using: .winding))
                        precondition(path.contains(model.points[length - 1].point, using: .winding))
                        count += 1
                    }
                }
            }
        }
        print("Canvas checks passed for \(count) strokes, 9 colors, 7 cold first frames, idle, restart and partial FPS")
    }

    // Measure the actual alpha left by the production tile painter. A stroke
    // count alone passes even when a very fine line leaves the bitmap blank.
    @MainActor private static func checkOverviewInk() {
        precondition(InkLayout.outlineWidth(at: 0.26) == 0)
        precondition(InkLayout.outlineWidth(at: 1) == 0)
        for zoom: CGFloat in [0.125, 0.13, 0.25] {
            let scale = InkLayout.overviewTier(zoom) * 2
            let edge = InkLayout.outlineWidth(at: zoom)
            for (style, tool) in [("单线", Instrument.pen), ("毛笔", .pen), ("铅笔", .pen), ("铅笔", .marker)] {
                var model = InkModel(zoom: zoom, settings: ToolSettings(style: style), instrument: tool)
                let samples = (0...8).map { i in
                    InkSample(point: CGPoint(x: CGFloat(8 + 6 * i) / scale, y: 16 / scale),
                              time: Double(i) / 120, force: 0.01, altitude: .pi / 2, azimuth: 0, roll: 0)
                }
                model.update(samples, ending: true)
                let path = model.path(model.points)
                let bounds = path.boundingBoxOfPath
                @MainActor func peakAlpha(_ extra: CGFloat) -> Int {
                    let g = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 256,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    g.clear(CGRect(x: 0, y: 0, width: 64, height: 32))
                    g.scaleBy(x: scale, y: scale)
                    InkLayout.paint(path, in: g, transform: .identity, color: CGColor(gray: 0, alpha: 1),
                                    marker: tool == .marker, evenOdd: false, outline: extra)
                    let bytes = g.data!.assumingMemoryBound(to: UInt8.self)
                    return (0..<32).map { Int(bytes[$0 * 256 + 32 * 4 + 3]) }.max()!
                }
                let peak = peakAlpha(edge)
                precondition(peak > 60 && path.boundingBoxOfPath == bounds)
                if tool == .marker { precondition(peak <= 120) }
                if style == "铅笔" && tool == .pen && zoom == 0.125 { precondition(peak > peakAlpha(0)) }
            }
        }
        print("Overview ink coverage passed for four tools at 12.5%, 13% and 25%")
    }

    // Run the production Core Animation layout immediately, before committing
    // a transaction or getting any GPU callbacks. Check a restored, scrolled board.
    @MainActor private static func checkFirstFrame(_ zoom: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let surface = CALayer(), group = CALayer(), ink = CAShapeLayer()
        let center = CGPoint(x: 4096, y: 8192)
        let viewport = CGRect(x: center.x * zoom - 320, y: center.y * zoom - 240, width: 640, height: 480)
        surface.bounds = viewport
        surface.addSublayer(group)
        group.addSublayer(ink)
        var model = InkModel(zoom: zoom, settings: ToolSettings(), instrument: .pen)
        let contact = InkSample(point: center, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        model.update([contact])
        InkLayout.position(group, in: viewport, zoom: zoom)
        InkLayout.draw(model.path(model.points), in: ink)
        let point = surface.convert(center, from: ink)
        precondition(abs(point.x - viewport.midX) < 0.01 && abs(point.y - viewport.midY) < 0.01)
        precondition(ink.bounds.contains(center) && group.bounds.contains(center))
        precondition(ink.path?.contains(center) == true)
    }

    private static func checkPhotoGroup() {
        let items = [3, 1, 4, 2].enumerated().map { offset, ref in
            TutorPhotos.Item(ref: ref, name: "照片.png",
                             frame: CGRect(x: 0, y: offset * 300, width: 400, height: 250),
                             visible: offset == 0)
        }
        let plan = TutorPhotos(items, question: "我写的 Bank account 对吗？")
        let refs = plan.requested()
        precondition(refs == [3, 1, 4, 2])
        precondition(Set(refs.map { plan.label($0, name: "照片.png", english: false) }).count == 4)
        let reads: [[String: Any]] = refs.map { ["ref": $0, "page": 1, "image": "test-\($0)"] }
        var photos = ["capture"]
        let payload = TutorPhotos.attach(reads, to: &photos)
        precondition(photos == ["capture", "test-3", "test-1", "test-4", "test-2"])
        precondition(payload.compactMap { $0["imageNumber"] as? Int } == [2, 3, 4, 5])
        precondition(payload.compactMap { $0["ref"] as? Int } == refs)
        precondition(payload.allSatisfy { $0["image"] == nil })
        let plain = TutorPhotos(items, question: "解释 cash 的意思")
        precondition(plain.requested().isEmpty)
        precondition(plain.requested(inspecting: 2) == refs)
        precondition(TutorPhotos.insufficient("我还没看到完整的题干和交易资料。"))
        precondition(plain.requested(missingEvidence: true, read: [3]) == [1, 4, 2])
        precondition(plain.requested(missingEvidence: true, read: Set(refs)).isEmpty)
        precondition(TutorPhotos(items, question: "只看第二张照片").requested() == [1])
        precondition(TutorPhotos(items, question: "请对比这四张图").requested() == refs)
        precondition(TutorPhotos(items, question: "核对第二张和第四张照片").requested() == [1, 2])
        precondition(TutorPhotos(items, question: "Only check the third image").requested() == [4])
        precondition(TutorPhotos(items, question: "只看选中的照片", selected: 2).requested() == [2])
        precondition(TutorPhotos(items, question: "只看第9张照片").requested().isEmpty)
        precondition(TutorPhotos(items, question: "不用看图，核对文字").requested().isEmpty)
        precondition(TutorPhotos(items, question: "只看截图").requested(inspecting: 3).isEmpty)
        precondition(TutorPhotos(items, question: "Use only the screenshot").requested(inspecting: 2).isEmpty)
        let skip = TutorPhotos(items, question: "不要看第二张图")
        precondition(skip.requested(inspecting: 1).isEmpty && skip.requested(inspecting: 3) == [3])
        print("Tutor checks passed for 4 distinct photo refs, capture mapping, missing evidence and explicit scope")
    }

    private static func checkDiagnostics() throws {
        var ring = TimingSeries()
        ring.prepare()
        ring.add(.nan)
        ring.add(.infinity)
        ring.add(-1)
        precondition(ring.values.isEmpty)
        let cap = ring.values.capacity
        let start = ProcessInfo.processInfo.systemUptime
        for n in 0..<144_000 { ring.add(n % 1000 == 0 ? 0.32 : 1.0 / 120) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        precondition(ring.values.capacity == cap && ring.values.count == 1200)
        precondition(ring.totals.count == 144_000 && ring.totals.peakMicros == 320_000 && ring.totals.over50ms == 144)
        ring.add(0.001)
        ring.add(0.002)
        precondition(TimingSeries.tail(ring.values, next: ring.next, limit: 2) == [0.001, 0.002])
        let summary = TimingSummary(ring.values)
        precondition(summary.p95 == 8333 && summary.p99 == 8333)
        let record = PerformanceCheckpoint(build: 123, updatedFrames: 144003, metal: 900,
                                           frames: ring.totals, callbacks: ring.totals, inputs: ring.totals)
        let samples = SampleReport(current: record, previous: record, frames: summary, callbacks: summary,
                                   inputs: summary, writing: summary, pan: TimingSummary([]), zoom: TimingSummary([]),
                                   hover: TimingSummary([]), preferredHz: 120)
        var history = DiagnosticHistory()
        let frame = #"{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[{"binaryName":"UIKitCore","address":1234,"subFrames":[{"binaryName":"MilesWrite","offsetIntoBinaryTextSegment":42,"address":9999}]}]}]}"#
        precondition(DiagnosticHistory.appFrames(Data(frame.utf8)).1 == [42])
        for i in 0..<18 {
            let crash = DeviceReport.Crash(signal: 6, exception: 10, binary: UUID(),
                offsets: Array(repeating: 4_294_967_295, count: 24), version: "129",
                period: 1_700_000_000 + i / 2, occurrence: i % 2)
            history.add(crash)
            history.add(crash)
        }
        let encoded = try JSONEncoder().encode(history)
        let restored = try JSONDecoder().decode(DiagnosticHistory.self, from: encoded)
        precondition(restored.crashes.count == 16 && restored.crashes == history.crashes)
        let exits = DeviceReport.Exits(period: 1_700_000_000, version: "129", mixedVersions: false,
                                       abnormal: 3, badAccess: 1, watchdog: 1, memoryLimit: 1,
                                       backgroundWatchdog: 1, backgroundMemoryLimit: 0, backgroundPressure: 1)
        let report = DeviceReport(samples: samples, incidents: [.init(period: 1_700_000_000, hangs: 1,
                                  longestHangMS: 638, cpu: 0, disk: 0)], exits: exits,
                                  version: "1.6.3", system: "17.0.0", device: "iPad", build: 123, memoryMB: 200,
                                  thermal: 1, refreshHz: 120, zoom: 120, lowPower: false, metal: true,
                                  events: ["launch", "writing"], frameMicros: Array(repeating: 8333, count: 60),
                                  crashes: restored.crashes)
        precondition(report.legacy.crashes.count == 3 && report.legacy.samples == nil && report.legacy.crashes[0].version == nil)
        if let file = CommandLine.arguments.dropFirst().first {
            try JSONEncoder().encode([report, report.legacy]).write(to: URL(fileURLWithPath: file))
        }
        print("Diagnostic checks passed for 144000 timing writes in \(elapsed * 1000) ms with fixed capacity, crash replay, offsets and legacy reports")
    }
}

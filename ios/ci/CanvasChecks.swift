import CoreGraphics
import Foundation

// The macOS job exercises the production model without UIKit or a simulator.
enum Instrument { case pen, marker, eraser }
struct ToolSettings {
    var angle: CGFloat = 35
    func width(_ instrument: Instrument) -> CGFloat { instrument == .marker ? 15 : 3 }
}

@main
enum CanvasChecks {
    static func main() {
        var window = FrameRateWindow()
        precondition(window.record(0) == nil)
        var seconds = 0
        for hz in [120, 60, 30, 120] {
            for tick in 1...hz {
                let value = window.record(Double(seconds) + Double(tick) / Double(hz))
                if tick == hz { precondition(value == hz) }
                else { precondition(value == nil) }
            }
            seconds += 1
        }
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
        for zoom: CGFloat in [0.22, 0.27, 1, 2] {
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
        print("Canvas checks passed for \(count) strokes, 9 colors and 4 consecutive FPS windows")
    }
}

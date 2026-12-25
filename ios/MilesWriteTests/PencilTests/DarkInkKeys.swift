import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    private typealias DisplayKey = CanvasController.AppearanceKey

    // Frozen reference from 7434e77. The second key lookup also protects
    // strokes sharing an identity with an unmodified white or colored stroke.
    @MainActor
    private func referenceDarkDisplay(_ source: PKDrawing, originals: inout [DisplayKey: PKInk]) -> PKDrawing {
        var strokes = source.strokes
        var keys = Set<DisplayKey>(), ambiguous = Set<DisplayKey>()
        for stroke in strokes {
            let key = DisplayKey(stroke)
            if !keys.insert(key).inserted { ambiguous.insert(key) }
        }
        for i in strokes.indices {
            let stroke = strokes[i], key = DisplayKey(stroke)
            let color = Paper.displayInk(stroke.ink.color, dark: true)
            guard !ambiguous.contains(key), !color.isEqual(stroke.ink.color) else { continue }
            originals[key] = stroke.ink
            strokes[i].ink = PKInk(stroke.ink.inkType, color: color)
        }
        return PKDrawing(strokes: strokes)
    }

    @MainActor
    func testDarkDisplayMatchesReferencePixelsAndOriginalColorsWithRepeatedKeys() throws {
        let date = Date(timeIntervalSinceReferenceDate: 100)
        var strokes: [PKStroke] = []
        for (index, color) in [UIColor.black, .white, .red, .black, .black.withAlphaComponent(0.5)].enumerated() {
            let position = CGPoint(x: 20 + CGFloat(index) * 30, y: 40)
            strokes.append(mark(position, PKInk(.pen, color: color), date: date))
        }
        // Same original path, different transforms and colors. Never infer the
        // original ink from the displayed white on any of these three marks.
        for (i, color) in [UIColor.white, .black].enumerated() {
            var copy = strokes[0]
            copy.transform = CGAffineTransform(translationX: CGFloat(i) * 30, y: 40)
            copy.ink = PKInk(.pen, color: color)
            strokes.append(copy)
        }
        let source = PKDrawing(strokes: strokes)
        var previous = [DisplayKey: PKInk](), current = [DisplayKey: PKInk]()
        let before = referenceDarkDisplay(source, originals: &previous)
        let after = CanvasController.darkDisplayDrawing(source, originals: &current)
        XCTAssertEqual(Set(previous.keys), Set(current.keys))
        XCTAssertEqual(current.count, 2)
        XCTAssertEqual(after.strokes.map { $0.ink.color.inkHex },
                       ["#000000", "#FFFFFF", "#FF0000", "#FFFFFF", "#FFFFFF", "#FFFFFF", "#000000"])
        XCTAssertEqual(after.strokes.map { $0.ink.color.cgColor.alpha }, strokes.map { $0.ink.color.cgColor.alpha })
        XCTAssertNil(current[DisplayKey(strokes[0])])
        XCTAssertEqual(after.strokes.count, strokes.count)
        for (display, original) in zip(after.strokes, strokes) {
            XCTAssertEqual(display.transform, original.transform)
            XCTAssertEqual(display.path.count, original.path.count)
            XCTAssertEqual(display.path.creationDate, original.path.creationDate)
            XCTAssertEqual(display.path.first?.location, original.path.first?.location)
            XCTAssertEqual(display.path.first?.force, original.path.first?.force)
        }
        let restored = CanvasController.canonicalInk(after, origin: .zero, originalInk: current)
        XCTAssertEqual(restored.strokes.map { $0.ink.color.inkHex }, strokes.map { $0.ink.color.inkHex })
        XCTAssertEqual(restored.strokes.map { $0.ink.color.cgColor.alpha }, strokes.map { $0.ink.color.cgColor.alpha })
        func pixels(_ drawing: PKDrawing) throws -> Data {
            let rect = CGRect(x: 0, y: 0, width: 180, height: 120)
            let raster = try XCTUnwrap(drawing.image(from: rect, scale: 2).cgImage)
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8,
                bytesPerRow: 1440, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.setBlendMode(.copy)
            bitmap.draw(raster, in: CGRect(x: 0, y: 0, width: 360, height: 240))
            return Data(bytes: try XCTUnwrap(bitmap.data), count: bitmap.bytesPerRow * bitmap.height)
        }
        let expected = try pixels(before)
        XCTAssertTrue(expected.contains { $0 != 0 })
        XCTAssertEqual(try pixels(after), expected)
        XCTAssertEqual(try pixels(restored), try pixels(source))
    }

    @MainActor
    func testDarkDisplayMappingCostOnIdenticalPaths() {
        let date = Date(timeIntervalSinceReferenceDate: 100)
        let ink = [PKInk(.pen, color: .black), PKInk(.pen, color: .blue), PKInk(.pen, color: .white)]
        #if targetEnvironment(simulator)
        let platform = "simulator"
        #else
        let platform = "device"
        #endif
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        var samples = [String]()
        for (count, copies) in [(200, false), (2_000, false), (2_000, true), (10_000, false)] {
            let drawing = PKDrawing(strokes: (0..<count).map { i -> PKStroke in
                let index = copies ? i % 100 : i
                let point = CGPoint(x: CGFloat(index % 100) * 10, y: CGFloat(index / 100) * 10)
                var stroke = mark(point, ink[index % ink.count], date: date, seed: UInt32(index + 1))
                if copies { stroke.transform = CGAffineTransform(translationX: 0, y: CGFloat(i / 100) * 10) }
                return stroke
            })
            @MainActor func elapsed(reference: Bool) -> Double {
                var originals = [DisplayKey: PKInk]()
                let start = ProcessInfo.processInfo.systemUptime
                let result = reference ? referenceDarkDisplay(drawing, originals: &originals)
                    : CanvasController.darkDisplayDrawing(drawing, originals: &originals)
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                XCTAssertEqual(result.strokes.count, count)
                XCTAssertEqual(originals.count, copies ? 0 : (count + 2) / 3)
                return ms
            }
            for trial in 0...8 {
                let oldFirst = trial.isMultiple(of: 2)
                let first = autoreleasepool { elapsed(reference: oldFirst) }
                let second = autoreleasepool { elapsed(reference: !oldFirst) }
                if trial > 0 {
                    let old = oldFirst ? first : second, new = oldFirst ? second : first
                    samples.append("strokes=\(count) copies=\(copies) trial=\(trial) referenceMS=\(old) orderedMS=\(new)")
                }
            }
        }
        for sample in samples {
            print("native-dark-v2 \(platform) \(configuration) iOS-\(UIDevice.current.systemVersion) \(sample)")
        }
    }
}

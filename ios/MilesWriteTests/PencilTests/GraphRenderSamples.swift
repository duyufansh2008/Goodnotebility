import UIKit
import XCTest
@testable import MilesWrite

/// Time only the synchronous work done when committing and displaying a graph.
/// No SwiftUI layout, physical presentation or hardware-dependent time limits.
private struct GraphRenderSample: Encodable {
    let iteration, layers, pngBytes, repeats: Int
    let thermal: Int
    let lowPower: Bool
    let makeBlockMS, firstDisplayMS, sameBatchMS, equalBatchMS, scaleBatchMS: Double
    let editMS, darkMS, aspectMS, remountMS: Double
    let reusedOnRemount: Bool
}

extension PencilTests {
    @MainActor
    func testGraphSurfaceReusesEqualUpdatesAndRendersEditedCurvesOnBothPapers() throws {
        let simple = MathGraph(width: 14, grid: false, layers: [GraphLayer(kind: .formula, text: "y=1", color: 0)])
        var layered = simple
        let sketch = (0..<1024).map { i in
            GraphPoint(-5 + Double(i) / 256, sin(Double(i) / 64))
        }
        layered.layers.insert(contentsOf: [
            GraphLayer(kind: .formula, text: "x*y=1"),
            GraphLayer(kind: .formula, text: "y=x"),
            GraphLayer(kind: .sketch, points: sketch)
        ], at: 0)

        var samples = [GraphRenderSample]()
        // Warm both workloads once, then alternate order. Release temporary
        // render buffers before the next sample. Log only after all captures.
        for iteration in 0...4 {
            let order = iteration.isMultiple(of: 2) ? [simple, layered] : [layered, simple]
            for graph in order {
                let sample = try autoreleasepool { try graphRenderSample(graph, iteration: iteration) }
                if iteration > 0 { samples.append(sample) }
            }
        }

        #if targetEnvironment(simulator)
        let target = "simulator"
        #else
        let target = "device"
        #endif
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        let device = UIDevice.current
        let environment = "\(target) \(device.model) \(configuration) iOS-\(device.systemVersion)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try samples.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        print("native-graph-v1 \(environment) n=\(lines.count)")
        for line in lines { print("native-graph-v1 \(line)") }
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = "native-graph-v1 \(environment).jsonl"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func graphRenderSample(_ source: MathGraph, iteration: Int) throws -> GraphRenderSample {
        let process = ProcessInfo.processInfo
        func elapsed(_ run: () -> Void) -> Double {
            let start = process.systemUptime
            run()
            return (process.systemUptime - start) * 1000
        }

        let frame = CGRect(x: 0, y: 0, width: 700, height: 400)
        let seed = BoardBlock(kind: .image, frame: frame)
        let start = process.systemUptime
        let block = try source.block(seed)
        let makeBlock = (process.systemUptime - start) * 1000
        let png = try XCTUnwrap(block.data)
        let stored = try XCTUnwrap(block.mathGraph)
        XCTAssertEqual(stored, source)

        let view = BoardGraphImage.Surface(frame: frame)
        let first = elapsed { view.display(stored, frameSize: frame.size, dark: false) }
        let backing = try XCTUnwrap(view.image)
        let repeats = 32
        let same = elapsed {
            for _ in 0..<repeats { view.display(stored, frameSize: frame.size, dark: false) }
        }
        XCTAssertTrue(view.image === backing)
        // The archive round trip gives us equal layers with independent storage.
        let equal = elapsed {
            for _ in 0..<repeats { view.display(source, frameSize: frame.size, dark: false) }
        }
        XCTAssertTrue(view.image === backing)
        // A proportional resize preserves this fixture's normalized backing size.
        let larger = CGSize(width: 1400, height: 800)
        let scale = elapsed {
            for _ in 0..<repeats { view.display(stored, frameSize: larger, dark: false) }
        }
        XCTAssertTrue(view.image === backing)

        var revised = stored
        let line = try XCTUnwrap(revised.layers.indices.last)
        revised.layers[line].text = "y=-1"
        let edit = elapsed { view.display(revised, frameSize: larger, dark: false) }
        let changed = try XCTUnwrap(view.image)
        let dark = elapsed { view.display(revised, frameSize: larger, dark: true) }
        let night = try XCTUnwrap(view.image)
        let size = CGSize(width: 700, height: 490)
        let aspect = elapsed { view.display(revised, frameSize: size, dark: true) }
        let resized = try XCTUnwrap(view.image)
        let second = BoardGraphImage.Surface(frame: CGRect(origin: .zero, size: size))
        let remount = elapsed { second.display(revised, frameSize: size, dark: true) }
        let remounted = try XCTUnwrap(second.image)

        let layered = source.layers.count > 1
        try checkGraphPixels(XCTUnwrap(UIImage(data: png)), height: 800, edited: false, dark: false, layered: layered)
        try checkGraphPixels(backing, height: 800, edited: false, dark: false, layered: layered)
        try checkGraphPixels(changed, height: 800, edited: true, dark: false, layered: layered)
        try checkGraphPixels(night, height: 800, edited: true, dark: true, layered: layered)
        try checkGraphPixels(resized, height: 980, edited: true, dark: true, layered: layered)
        try checkGraphPixels(remounted, height: 980, edited: true, dark: true, layered: layered)
        return GraphRenderSample(iteration: iteration, layers: source.layers.count, pngBytes: png.count, repeats: repeats,
                                 thermal: process.thermalState.rawValue, lowPower: process.isLowPowerModeEnabled,
                                 makeBlockMS: makeBlock, firstDisplayMS: first,
                                 sameBatchMS: same, equalBatchMS: equal, scaleBatchMS: scale,
                                 editMS: edit, darkMS: dark, aspectMS: aspect, remountMS: remount,
                                 reusedOnRemount: remounted === resized)
    }

    // This fixture spans 14 graph units at 1400 pixels. At x = 4.5 only
    // the blue horizontal line can hit y = ±1. Its old position must clear.
    @MainActor
    private func checkGraphPixels(_ image: UIImage, height: Int, edited: Bool, dark: Bool, layered: Bool) throws {
        let raster = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(raster.width, 1400)
        XCTAssertEqual(raster.height, height)
        let pixel = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.setBlendMode(.copy)
        for (x, offset) in [(1150, -100), (1150, 100), (950, -250)] {
            let crop = CGRect(x: x, y: height / 2 + offset, width: 1, height: 1)
            let dot = try XCTUnwrap(raster.cropping(to: crop))
            pixel.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let data = try XCTUnwrap(pixel.data)
            let red = Int(data.load(as: UInt8.self))
            let blue = Int(data.load(fromByteOffset: 2, as: UInt8.self))
            XCTAssertEqual(data.load(fromByteOffset: 3, as: UInt8.self), 255)
            if x == 950 {
                // Only the layered graph draws y = x through (2.5, 2.5).
                if layered { XCTAssertTrue(dark ? red > 165 : red < 90) }
                else { XCTAssertTrue(dark ? red < 60 : red > 225) }
            } else if offset == (edited ? 100 : -100) {
                XCTAssertGreaterThan(blue - red, 60)
            } else {
                XCTAssertLessThan(abs(blue - red), 10)
                XCTAssertTrue(dark ? red < 60 : red > 225)
            }
        }
    }
}

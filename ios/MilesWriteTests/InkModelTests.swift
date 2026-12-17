import PencilKit
import XCTest
@testable import MilesWrite

private struct WebReference: Decodable {
    struct Trace: Decodable {
        let label: String, tool: String
        let size: CGFloat, angle: CGFloat, zoom: CGFloat, ms: TimeInterval
        let points, future, ink, prediction, contacts: [[Double]]
    }
    struct Geometry: Decodable { let kind: String, values: [Double] }
    struct Outline: Decodable {
        let outline: [[Double]]
        let shape, adjusted: Geometry?
        let knot: [Double]?
    }
    let traces: [Trace], shapes: [Outline]
}

final class InkModelTests: XCTestCase {
    private func sample(_ args: [Double]) -> InkSample {
        func value(_ index: Int, _ defaultValue: Double) -> Double { index < args.count ? args[index] : defaultValue }
        return InkSample(point: CGPoint(x: args[0], y: args[1]), time: args[2] / 1000,
                         force: value(3, 0.5), altitude: value(4, .pi / 2), azimuth: value(5, 0), roll: value(6, 0))
    }

    private func compare(_ actual: [Double], _ expected: [Double], _ context: String) {
        XCTAssertEqual(actual.count, expected.count, context)
        for (a, b) in zip(actual, expected) { XCTAssertEqual(a, b, accuracy: 1e-8, context) }
    }

    private func checkPoints(_ points: [InkSample], _ expected: [[Double]], _ name: String) {
        XCTAssertEqual(points.count, expected.count, name)
        for (p, v) in zip(points, expected) {
            compare([p.point.x, p.point.y, p.time * 1000, p.force, p.altitude, p.azimuth, p.roll], v, name)
        }
    }

    func testWebReferenceInkAndPrediction() throws {
        let vectors = try JSONDecoder().decode(WebReference.self, from: Data(webInkVectors.utf8))
        XCTAssertEqual(vectors.traces.count, 12)
        for trace in vectors.traces {
            let instrument: Instrument = trace.tool == "pencil" ? .pen : trace.tool == "marker" ? .marker : .eraser
            var model = InkModel(zoom: trace.zoom, size: trace.size, angle: trace.angle, instrument: instrument)
            model.frameDuration = trace.ms / 1000
            let real = trace.points.map(sample)
            for n in 1...real.count { model.update(Array(real.prefix(n)), predictions: trace.future.map(sample)) }
            checkPoints(model.points, trace.ink, trace.label)
            checkPoints(model.predicted, trace.prediction, trace.label)
            XCTAssertEqual(model.raw.count, trace.contacts.count)
            for (s, contact) in zip(model.raw, trace.contacts) {
                let n = model.nib(s)
                let edge = n.support(nx: -0.6, ny: 0.8)
                compare([n.rx, n.ry, n.angle, edge.x, edge.y], contact, trace.label)
            }
            model.update(real, predictions: trace.future.map(sample), now: model.predictionExpiry)
            XCTAssertTrue(model.predicted.isEmpty)
            model.update(real, ending: true)
            XCTAssertEqual(model.stableCount, real.count)
            checkPoints(model.points, trace.ink, trace.label)
        }
    }

    func testWebShapesAndWindingCue() throws {
        let vectors = try JSONDecoder().decode(WebReference.self, from: Data(webInkVectors.utf8))
        XCTAssertEqual(vectors.shapes.count, 6)
        for entry in vectors.shapes {
            var model = InkModel(zoom: 1, settings: ToolSettings(), instrument: .pen)
            model.update(entry.outline.enumerated().map { sample($0.element + [Double($0.offset) * 6]) })
            let fitted = model.fittedShape()
            let held = try XCTUnwrap(model.raw.last?.point)
            let adjusted = fitted?.adjusted(from: held, to: CGPoint(x: 20, y: -45))
            for (native, web) in [(fitted, entry.shape), (adjusted, entry.adjusted)] {
                XCTAssertEqual(native?.kind.rawValue, web?.kind)
                if let shape = native, let expected = web {
                    compare([shape.center.x, shape.center.y, shape.rx, shape.ry, shape.angle],
                            expected.values, expected.kind)
                    XCTAssertFalse(shape.path.isEmpty)
                    if expected.kind == "line" { XCTAssertEqual(shape.vertices.count, 2) }
                }
            }
            let knot = model.inkKnot()
            XCTAssertEqual(knot == nil, entry.knot == nil)
            if let knot, let expected = entry.knot { compare([knot.center.x, knot.center.y, knot.radius], expected, "AI gesture") }
        }
    }

    func testOnlyUIKitSamplesCanExtendTheTemporaryTip() throws {
        let real = [[0.0,0,0], [1,0,5], [2,0,10], [3,0,15], [4,0,20]].map(sample)
        let future = [sample([6,0,30])]
        var live = InkModel(zoom: 1, settings: ToolSettings(), instrument: .pen)
        live.update(real)
        XCTAssertTrue(live.predicted.isEmpty)
        live.update(real, predictions: future)
        XCTAssertEqual(live.predicted, future)
        live.update(real, predictions: future, presentationTime: 0.025)
        let tip = try XCTUnwrap(live.predicted.last)
        XCTAssertEqual(tip.point.x, 5, accuracy: 1e-8)
        XCTAssertEqual(tip.time, 0.025, accuracy: 1e-8)
        live.update(real, predictions: future, presentationTime: 0.020)
        XCTAssertTrue(live.predicted.isEmpty)
        live.update(real, predictions: future)
        live.update(real)
        XCTAssertTrue(live.predicted.isEmpty)
        live.update(real, predictions: future, ending: true)
        XCTAssertEqual(live.raw, real)
        XCTAssertEqual(live.points, real)
        XCTAssertTrue(live.predicted.isEmpty)
    }

    @MainActor
    func testLiftPreservesPreviewFootprintAndTiltAfterReload() throws {
        let samples = [[40.0,40,0,0.3,1,2,1], [40,90,6,0.4,1.3,1,0],
                       [41,92,10,0.5,1.2,1,0.4], [92,80,14,0.22,1.45,2,0.9]].map(sample)
        for tool in [Instrument.pen, .marker] {
            var model = InkModel(zoom: 1, settings: ToolSettings(), instrument: tool)
            model.update(samples)
            let real = model.points
            let path = model.path(real)
            model.update(samples + [sample([92,80,18,0,0,0,0])], ending: true)
            XCTAssertEqual(real, model.points)
            let ink = try XCTUnwrap(model.stroke(color: .black))
            let mask = try XCTUnwrap(ink.mask)
            let expected = path.boundingBoxOfPath
            XCTAssertEqual(mask.bounds.minX, expected.minX, accuracy: 0.1)
            XCTAssertEqual(mask.bounds.maxY, expected.maxY, accuracy: 0.1)
            XCTAssertEqual(mask.bounds.maxX, expected.maxX, accuracy: 0.1)
            let drawing = try PKDrawing(data: PKDrawing(strokes: [ink]).dataRepresentation())
            XCTAssertEqual(drawing.strokes.count, 1)
            let restored = try XCTUnwrap(drawing.strokes.first?.mask)
            for p in real { XCTAssertTrue(restored.contains(p.point)) }
            XCTAssertFalse(restored.contains(CGPoint(x: 84, y: 50)))
            let scene = Board(drawing: drawing)
            let web = try WebBoard.export(scene, visible: CGRect(x: 0, y: 0, width: 150, height: 150))
            let roundTrip = try WebBoard.read(web, viewport: CGSize(width: 150, height: 150))
            XCTAssertFalse(roundTrip.drawing.strokes.isEmpty)
        }
    }

    @MainActor
    func testRenderedLiftDoesNotSpillOutsideBrushAtElbow() throws {
        let samples = (0...64).map { i -> InkSample in
            let x = 24.0 + Double(max(0, i - 32))
            let y = 24.0 + Double(min(32, i))
            return sample([x, y, Double(i) * 4, 0.9, 0.44, 1.2, 0.4])
        }
        let rect = CGRect(x: 0, y: 0, width: 96, height: 96)
        let scale: CGFloat = 3
        var model = InkModel(zoom: 1, size: 7, angle: 0, instrument: .pen)
        model.update(samples)
        let preview = model.path(model.points)
        model.update(samples + [sample([56, 56, 270, 0, 0, 0, 0])], ending: true)
        let stroke = try XCTUnwrap(model.stroke(color: .black))
        let archived = try PKDrawing(data: PKDrawing(strokes: [stroke]).dataRepresentation())
        // PencilKit may return a UIImage backed by an inverted CGImage. Render both
        // through UIKit in identical point coordinates before comparing their alpha.
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(bounds: rect, format: format)
        let original = renderer.image { ctx in
            ctx.cgContext.addPath(preview)
            ctx.cgContext.fillPath()
        }
        let committed = renderer.image { _ in
            archived.image(from: rect, scale: scale).draw(in: rect)
        }
        func raster(_ image: UIImage) throws -> [UInt8] {
            let cg = try XCTUnwrap(image.cgImage)
            let w = cg.width, h = cg.height
            let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return (0..<(w * h)).map { bytes[$0 * 4 + 3] }
        }
        let live = try raster(original), saved = try raster(committed)
        let width = try XCTUnwrap(original.cgImage).width
        let count = live.filter { $0 > 127 }.count
        let seen = saved.filter { $0 > 127 }.count
        let radius = Int(ceil(0.75 * scale))
        func spill(_ foreground: [UInt8], outside reference: [UInt8]) -> Int {
            var total = 0
            pixel: for index in foreground.indices where foreground[index] > 127 && reference[index] <= 127 {
                for y in -radius...radius {
                    for x in -radius...radius where x*x + y*y <= radius*radius {
                        let j = index + y * width + x
                        if reference.indices.contains(j) && reference[j] > 127 { continue pixel }
                    }
                }
                total += 1
            }
            return total
        }
        let extra = spill(saved, outside: live), missing = spill(live, outside: saved)
        print("Elbow alpha pixels live=\(count) saved=\(seen) outside=\(extra) missing=\(missing)")
        XCTAssertGreaterThan(count, 500)
        XCTAssertLessThanOrEqual(extra, count / 100)
        XCTAssertLessThanOrEqual(missing, count / 100)
        XCTAssertLessThanOrEqual(abs(seen - count), count / 20)
        if extra > 0 || missing > 0 {
            for image in [original, committed] {
                let attachment = XCTAttachment(image: image)
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testHoverCursorCapsLeadAndRejectsTurns() {
        var cursor = InkModel.Cursor()
        let model = InkModel(zoom: 2, settings: ToolSettings(), instrument: .pen)
        _ = cursor.update(sample([0, 0, 0]), model: model)
        let measured = cursor.update(sample([5, 0, 5]), model: model)
        XCTAssertEqual(measured.point.x, 5)
        let ahead = cursor.update(sample([10, 0, 10, 0.5, 1.5, 0.2, 0]), model: model)
        XCTAssertEqual(ahead.point.x, 12, accuracy: 1e-8)
        XCTAssertEqual(ahead.shadowAngle, 0.32, accuracy: 1e-8)
        let turn = cursor.update(sample([10, 4, 15, 0.5, 1.5, 1.5, 0]), model: model)
        XCTAssertEqual(turn.point, CGPoint(x: 10, y: 4))
        XCTAssertEqual(turn.shadowAngle, 1.5, accuracy: 1e-8)
    }

    func testIncrementalCorrectionDedupAndContactWinding() throws {
        var model = InkModel(zoom: 2, settings: ToolSettings(), instrument: .pen)
        var input = [[0.0,0,0],[1,.zero,10],[1,0,13],[3,0,20],[5,0,30]].map(sample)
        model.update(input)
        XCTAssertEqual(model.raw.count, 4)
        XCTAssertEqual(model.stableCount, 3)
        XCTAssertEqual(try XCTUnwrap(model.holdDeadline), 0.48, accuracy: 1e-9)
        input[1] = sample([1,0.1,10,0.75])
        XCTAssertEqual(model.update(input, changedFrom: 1), 0)
        var rebuilt = InkModel(zoom: 2, settings: ToolSettings(), instrument: .pen)
        rebuilt.update(input)
        XCTAssertEqual(model.points, rebuilt.points)
        XCTAssertEqual(model.raw.count, 5)
        let path = model.path(model.points)
        for p in model.points { XCTAssertTrue(path.contains(p.point, using: .winding)) }
        input.append(sample([20,0,40,0]))
        model.update(input, ending: true)
        XCTAssertEqual(model.points.last?.force, 0.5)
        XCTAssertTrue(model.path(model.points).contains(CGPoint(x: 12, y: 0)))
        XCTAssertFalse(model.path(model.points).contains(CGPoint(x: 12, y: 18)))
    }
}

// Regenerate with bun ios/ci/check-ink-model.ts --update. Web times are milliseconds.
private let webInkVectors = #"""
{"traces":[
{"label":"light pressure and tilt","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,1,0,0,0,0.7,1],[1,1.35,12,0.23,0.1,0.9,1.4],[2,1,23,1,1.55,0,0.1]],"future":[],"ink":[[0,1,0,0,0,0.7,1],[1,1.270387131604,12,0.23,0.1,0.9,1.4],[2,1,23,1,1.55,0,0.1]],"prediction":[],"contacts":[[1.3,0.39,1.7,-0.229775959799,1.262636370851],[3.08896582464,0.9350296609884,2.3,-2.039281633658,2.318875249458],[1.951349165574,1.949814489734,0.1,-1.171222054983,1.559364740602]]},
{"label":"marker broad edge","tool":"marker","size":23,"angle":1.4,"zoom":1,"ms":16.66666666667,"points":[[0,0,0,0.32,1.4,1.6,2.3],[2,0.1,16,0.87,0.65,2.3,3.8],[4,0,39,0.5,1.35,1,1]],"future":[],"ink":[[0,0,0,0.32,1.4,1.6,2.3],[2,0.1,16,0.87,0.65,2.3,3.8],[4,0,39,0.5,1.35,1,1]],"prediction":[],"contacts":[[11.4632,6.419392,3.7,-4.826411922561,4.467616288758],[12.9812,7.269472,7.5,-1.068516720552,10.84954832852],[11.96,6.6976,3.4,-8.166160902151,3.453393674716]]},
{"label":"round eraser","tool":"eraser","size":31,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,0,0,0.1,0.2,0.3,0.4]],"future":[],"ink":[[0,0,0,0.1,0.2,0.3,0.4]],"prediction":[],"contacts":[[15.5,15.5,0,-9.3,12.4]]},
{"label":"slow cross-axis jitter","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,0,2],[1.5,0.42,11],[3.2,0.1,20],[4.7,-0.28,31],[6,0,40]],"future":[],"ink":[[0,0,2,0.5,1.570796326795,0,0],[1.502842999098,0.3290240288715,11,0.5,1.570796326795,0,0],[3.196679593714,0.08482099983742,20,0.5,1.570796326795,0,0],[4.703247704721,-0.1890642678158,31,0.5,1.570796326795,0,0],[6,0,40,0.5,1.570796326795,0,0]],"prediction":[],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"steeper zoom protects detail","tool":"pencil","size":2.5,"angle":0,"zoom":6,"ms":16.66666666667,"points":[[0,0,0],[1,0.21,8],[2,0,16]],"future":[],"ink":[[0,0,0,0.5,1.570796326795,0,0],[1,0.21,8,0.5,1.570796326795,0,0],[2,0,16,0.5,1.570796326795,0,0]],"prediction":[],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"no smoothing after pause","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,0,0],[1,0.1,90],[2,0,96]],"future":[],"ink":[[0,0,0,0.5,1.570796326795,0,0],[1,0.1,90,0.5,1.570796326795,0,0],[2,0,96,0.5,1.570796326795,0,0]],"prediction":[],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"120Hz pressure stays real","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":8.333333333333,"points":[[1,2,0],[5,2,4],[9,2,8,0.67,1.1,2,3]],"future":[[11,2,10,1,0.12,0,0],[14,2,13],[26,2,25]],"ink":[[1,2,0,0.5,1.570796326795,0,0],[5,2,4,0.5,1.570796326795,0,0],[9,2,8,0.67,1.1,2,3]],"prediction":[[11,2,10,0.67,1.1,2,3],[14,2,13,0.67,1.1,2,3],[17.33333333333,2,16.33333333333,0.67,1.1,2,3]],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[2.242194273397,1.610519910219,5,-1.012885403793,1.959477901552]]},
{"label":"straight distance clipped","tool":"pencil","size":2.5,"angle":0,"zoom":2,"ms":16.66666666667,"points":[[1,1,0],[31,1,3]],"future":[[71,1,11]],"ink":[[1,1,0,0.5,1.570796326795,0,0],[31,1,3,0.5,1.570796326795,0,0]],"prediction":[[43,1,5.4,0.5,1.570796326795,0,0]],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"oblique short lookahead","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,0,0],[4,0,4],[8,3,9]],"future":[[20,12,24]],"ink":[[0,0,0,0.5,1.570796326795,0,0],[4,0,4,0.5,1.570796326795,0,0],[8,3,9,0.5,1.570796326795,0,0]],"prediction":[[18.66666666667,11,22.33333333333,0.5,1.570796326795,0,0]],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"corner cancels future","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,0,0],[5,0,5],[5,6,11]],"future":[[5,20,18]],"ink":[[0,0,0,0.5,1.570796326795,0,0],[5,0,5,0.5,1.570796326795,0,0],[5,6,11,0.5,1.570796326795,0,0]],"prediction":[],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"extrapolation rejects reversal","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,1,0],[9,2,8]],"future":[[9,2,8],[1,1,10]],"ink":[[0,1,0,0.5,1.570796326795,0,0],[9,2,8,0.5,1.570796326795,0,0]],"prediction":[],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]},
{"label":"stationary ignores forecast","tool":"pencil","size":2.5,"angle":0,"zoom":1,"ms":16.66666666667,"points":[[0,0,0],[0.12,0,5]],"future":[[2,0,12]],"ink":[[0,0,0,0.5,1.570796326795,0,0],[0.12,0,5,0.5,1.570796326795,0,0]],"prediction":[],"contacts":[[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176],[1.52530483272,1.52530483272,0,-0.9151828996323,1.220243866176]]}
],"shapes":[
{"outline":[[0,0],[1,0.05],[15,0.4],[90,0.2]],"shape":{"kind":"line","values":[45,0.1,45.00011111097,0,0.002222218564254]},"adjusted":{"kind":"line","values":[10,-22.5,24.62214450449,0,-1.152571997216]}},
{"outline":[[1,5],[61.11985362223,26.94545967715],[39.17439394508,87.06531329938],[-20.94545967715,65.11985362223],[1,5]],"shape":{"kind":"square","values":[20.08719697254,46.03265664969,32.02987882072,32.02987882072,0.3490658503989]},"adjusted":{"kind":"square","values":[20.08719697254,46.03265664969,64.4299413206,64.4299413206,0.7835061493432]}},
{"outline":[[1,5],[79.99922314974,66.31168519734],[45.66467943922,110.5512501612],[-33.33454371051,49.23956496385],[1,5]],"shape":{"kind":"rectangle","values":[23.33233971961,57.7756250806,50.09004305061,28.15304711385,0.6632251157578]},"adjusted":{"kind":"rectangle","values":[23.33233971961,57.7756250806,89.88104645927,50.51753165901,1.031121031557]}},
{"outline":[[18,0],[16.6298315852,6.888301782572],[12.72792206136,12.72792206136],[6.888301782572,16.6298315852],[1.102182119233e-15,18],[-6.888301782572,16.6298315852],[-12.72792206136,12.72792206136],[-16.6298315852,6.888301782572],[-18,2.204364238465e-15],[-16.6298315852,-6.888301782572],[-12.72792206136,-12.72792206136],[-6.888301782572,-16.6298315852],[-3.306546357698e-15,-18],[6.888301782572,-16.6298315852],[12.72792206136,-12.72792206136],[16.6298315852,-6.888301782572],[18,-4.40872847693e-15]],"shape":{"kind":"circle","values":[0,0,17.78747123292,17.78747123292,0]},"adjusted":{"kind":"circle","values":[0,0,48.66285411848,48.66285411848,-1.152571997216]},"knot":[0,0,18]},
{"outline":[[0,0],[2,3]]},
{"outline":[[0,2],[5,16],[88,0],[14,20]]}
]}
"""#

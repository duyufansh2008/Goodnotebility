import XCTest
import Metal
@testable import MilesWrite

final class PencilTests: XCTestCase {
    func testMetalGeometryMatchesTiltedContactsAndSupportBridge() throws {
        XCTAssertEqual(MemoryLayout<MetalInkPrimitive>.stride, 64)
        let a = InkSample(point: CGPoint(x: 17, y: 23), time: 0, force: 0.23, altitude: 1.3, azimuth: 0.4, roll: 0.5)
        let b = InkSample(point: CGPoint(x: 20, y: 27), time: 0.005, force: 0.95, altitude: 0.2, azimuth: 1.6, roll: 0.9)
        for instrument in [Instrument.pen, .marker] {
            var model = InkModel(zoom: 2, size: 10, angle: 0.37, instrument: instrument)
            model.update([a, b])
            let first = try XCTUnwrap(MetalInkPrimitive(model, index: 0))
            XCTAssertEqual(first.pose.z, 0)
            let next = try XCTUnwrap(MetalInkPrimitive(model, index: 1))
            let nib = model.nib(b)
            XCTAssertEqual(next.centerRadii, SIMD4<Float>(20, 27, Float(nib.rx), Float(nib.ry)))
            XCTAssertEqual(next.pose, SIMD4<Float>(Float(cos(nib.angle)), Float(sin(nib.angle)), 1, 0))
            let p = model.nib(a).support(nx: -0.8, ny: 0.6)
            let q = nib.support(nx: -0.8, ny: 0.6)
            XCTAssertEqual(next.ab, SIMD4<Float>(Float(17+p.x), Float(23+p.y), Float(17-p.x), Float(23-p.y)))
            XCTAssertEqual(next.cd, SIMD4<Float>(Float(20-q.x), Float(27-q.y), Float(20+q.x), Float(27+q.y)))
            XCTAssertNil(MetalInkPrimitive(model, index: 2))
        }
    }

    func testMetalMarkerUnionAndViewportWhenMetalIsAvailable() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let resources = try XCTUnwrap(MetalInkResources(device))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: desc))
        var model = InkModel(zoom: 2, size: 8, angle: 0, instrument: .marker)
        let samples = [12, 36, 12].enumerated().map { index, x in
            InkSample(point: CGPoint(x: x, y: 26), time: Double(index) * 0.01,
                      force: 1, altitude: .pi / 2, azimuth: 0, roll: 0)
        }
        model.update(samples)
        let buffer = resources.buffers[0].contents().assumingMemoryBound(to: MetalInkPrimitive.self)
        for i in model.points.indices { buffer[i] = try XCTUnwrap(MetalInkPrimitive(model, index: i)) }
        let command = try XCTUnwrap(resources.queue.makeCommandBuffer())
        let view = CGRect(x: 16, y: 20, width: 64, height: 64)
        XCTAssertTrue(resources.encode(command, slot: 0, texture: target, view: view, scale: 1,
                                       model: model, color: SIMD4<Float>(1, 0, 0, 1)))
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        pixels.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: 256, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
        }
        // Both passes overlap at the middle. Check BGRA premultiplication and the clear area.
        for x in [8, 32, 56] {
            let i = (32 * 64 + x) * 4
            XCTAssertEqual(pixels[i], 0)
            XCTAssertEqual(pixels[i + 1], 0)
            XCTAssertEqual(Int(pixels[i + 2]), 117, accuracy: 1)
            XCTAssertEqual(Int(pixels[i + 3]), 117, accuracy: 1)
        }
        XCTAssertEqual(pixels[3], 0)
    }

    func testRealSamplesKeepCorrectionsButExcludePredictions() {
        let first = InkSample(point: .zero, time: 1, force: 0.2, altitude: 1, azimuth: 0, roll: 0)
        let corrected = InkSample(point: .zero, time: 1, force: 0.7, altitude: 0.9, azimuth: 2, roll: 1.4)
        let ghost = InkSample(point: CGPoint(x: 5, y: 5), time: 2, force: 0.8, altitude: 1, azimuth: 0, roll: 0)
        var trace = StrokeTrace()
        trace.append(first, estimate: 40)
        trace.predict([ghost])
        trace.revise(first, estimate: 41, final: true)
        trace.revise(corrected, estimate: 40, final: true)
        trace.revise(first, estimate: 40, final: true)
        trace.finish()
        XCTAssertEqual(trace.samples, [corrected])
        XCTAssertTrue(trace.preview.isEmpty)
    }
}

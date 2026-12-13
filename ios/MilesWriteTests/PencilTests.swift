import XCTest
@testable import MilesWrite

final class PencilTests: XCTestCase {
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

import AVFoundation
import CoreVideo
import Darwin
import XCTest
@testable import MilesWrite

extension DocsTests {
    // A local, silent movie with a real advancing timeline. No camera,
    // microphone, network, or bundled student media.
    private static func shelfMovie() async throws -> BoardBlock {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let source = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        guard writer.canAdd(track) else { throw DocumentError.unsupported }
        writer.add(track)
        guard writer.startWriting() else { throw writer.error ?? DocumentError.unsupported }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(source.pixelBufferPool)
        let deadline = ContinuousClock.now + .seconds(12)
        for index in 0..<24 {
            while !track.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? DocumentError.unsupported
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            var supplied: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &supplied), kCVReturnSuccess)
            let pixels = try XCTUnwrap(supplied)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let address = CVPixelBufferGetBaseAddress(pixels) {
                memset(address, 32 + Int32(index * 8), CVPixelBufferGetBytesPerRow(pixels) * 64)
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            guard source.append(pixels, withPresentationTime: CMTime(value: Int64(index), timescale: 2)) else {
                throw writer.error ?? DocumentError.unsupported
            }
        }
        track.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? DocumentError.unsupported }
        return BoardBlock(kind: .video, title: "Lesson", data: try Data(contentsOf: url), videoType: "video/quicktime")
    }

    @MainActor
    private func waitForPlayback(_ player: AVPlayer, past time: Double) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(player.currentTime().seconds > time && player.timeControlStatus == .playing) {
            guard ContinuousClock.now < deadline, player.currentItem?.status != .failed else {
                throw player.currentItem?.error ?? DocumentError.unsupported
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor
    func testShelfPausesOnlyItsOwnCanvasVideoAndPreservesPositionUntilManualPlay() async throws {
        let block = try await Self.shelfMovie()
        let url = try await Documents.videoFile(block)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = CanvasRenderState(), other = CanvasRenderState()
        first.setVideoVisible(true)
        other.setVideoVisible(true)
        let surface = first.mountVideo(), peer = other.mountVideo()
        let video = AVPlayer(url: url), reference = AVPlayer(url: url)
        defer { video.pause(); reference.pause() }
        XCTAssertTrue(surface.start(video, for: try XCTUnwrap(surface.requestPlay())))
        try await waitForPlayback(video, past: 0.25)
        XCTAssertTrue(peer.start(reference, for: try XCTUnwrap(peer.requestPlay())))
        try await waitForPlayback(reference, past: 0.35)
        XCTAssertGreaterThan(video.rate, 0)
        first.setVideoVisible(false)
        let stopped = video.currentTime().seconds
        XCTAssertGreaterThan(stopped, 0)
        XCTAssertEqual(video.rate, 0)
        XCTAssertNil(surface.requestPlay())
        // Observe another player's progress instead of assuming startup time.
        let peerTime = reference.currentTime().seconds
        try await waitForPlayback(reference, past: peerTime + 0.25)
        XCTAssertEqual(video.currentTime().seconds, stopped, accuracy: 0.05)
        first.setVideoVisible(true)
        let position = reference.currentTime().seconds
        try await waitForPlayback(reference, past: position + 0.25)
        XCTAssertEqual(video.rate, 0)
        XCTAssertEqual(video.currentTime().seconds, stopped, accuracy: 0.05)
        video.play()
        try await waitForPlayback(video, past: stopped + 0.25)
        _ = first.mountVideo()
        XCTAssertEqual(video.rate, 0)
        XCTAssertNil(surface.requestPlay())
        XCTAssertEqual(try Data(contentsOf: url), try XCTUnwrap(block.data))
    }

    @MainActor
    func testCoveringOrReplacingAVideoInvalidatesItsPendingPlayEvenAfterReturning() throws {
        let canvas = CanvasRenderState()
        let first = canvas.mountVideo()
        XCTAssertNil(first.requestPlay())
        canvas.setVideoVisible(true)
        let old = try XCTUnwrap(first.requestPlay())
        canvas.setVideoVisible(false)
        canvas.setVideoVisible(true)
        let candidate = AVPlayer()
        XCTAssertFalse(first.start(candidate, for: old))
        let beforeInactivity = try XCTUnwrap(first.requestPlay())
        first.cancel(beforeInactivity)
        XCTAssertFalse(first.start(candidate, for: beforeInactivity))
        let beforeSwitch = try XCTUnwrap(first.requestPlay())
        let next = canvas.mountVideo()
        XCTAssertNil(first.requestPlay())
        XCTAssertFalse(first.start(candidate, for: beforeSwitch))
        XCTAssertFalse(next.start(candidate, for: beforeSwitch))
        XCTAssertNotNil(next.requestPlay())
        XCTAssertEqual(candidate.rate, 0)
    }
}

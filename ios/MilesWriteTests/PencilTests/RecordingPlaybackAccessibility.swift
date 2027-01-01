import AVFoundation
import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testRecordingPlaybackPresentationFollowsRealPlayerThroughNaturalEnd() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "silent-playback-fixture.m4a")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
            let writer = try AVAudioFile(forWriting: audio, settings: settings)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 44100))
            pcm.frameLength = pcm.frameCapacity
            let samples = try XCTUnwrap(pcm.floatChannelData)[0]
            for index in 0..<Int(pcm.frameLength) { samples[index] = 0 }
            for _ in 0..<4 { try writer.write(from: pcm) }
        }
        let reader = try AVAudioFile(forReading: audio)
        let clip = Recording.Clip(duration: Double(reader.length) / reader.processingFormat.sampleRate,
                                  audio: try Data(contentsOf: audio))
        XCTAssertGreaterThan(clip.duration, 3)
        let item = BoardBlock(kind: .recording, title: "Synthetic classroom audio",
                              frame: CGRect(x: 4096, y: 4096, width: 340, height: 126),
                              recording: Recording(clips: [clip]))
        let url = folder.appending(path: "class.mwpk")
        let store = BoardStore(url: url)
        try store.save(Board(blocks: [item]), sharePDF: false)
        let board = makeBoard(url), voice = board.voice
        XCTAssertTrue(board.ready)
        defer { voice.close() }
        voice.followInk = false
        voice.skipSilence = false
        voice.rate = 1
        voice.open(try XCTUnwrap(board.blocks.first { $0.id == item.id }))
        XCTAssertEqual(voice.itemID, item.id)

        // Both actual SwiftUI playback surfaces use this same presentation.
        // The component test checks the real player's state and the label
        // values, not the sound of VoiceOver's spoken output.
        func expect(playing: Bool, line: UInt = #line) {
            XCTAssertEqual(voice.playing, playing, line: line)
            let p = RecordingPlaybackPresentation(playing: voice.playing)
            XCTAssertEqual(p.accessibilityLabel,
                           playing ? Text("暂停播放录音", tableName: "Recording") : Text("播放录音", tableName: "Recording"),
                           line: line)
            XCTAssertEqual(p.symbol(circled: true), playing ? "pause.circle.fill" : "play.circle.fill", line: line)
            XCTAssertEqual(p.symbol(circled: false), playing ? "pause.fill" : "play.fill", line: line)
        }

        expect(playing: false)
        voice.togglePlay()
        expect(playing: true)
        XCTAssertTrue(voice.error.isEmpty)

        // Seeking a playing recording keeps the next action Pause.
        voice.seek(0.6)
        expect(playing: true)
        XCTAssertEqual(voice.elapsed, 0.6, accuracy: 0.001)
        voice.togglePlay()
        expect(playing: false)
        // Seeking while paused does not secretly resume it.
        voice.seek(0.2)
        expect(playing: false)
        XCTAssertEqual(voice.elapsed, 0.2, accuracy: 0.001)
        voice.togglePlay()
        expect(playing: true)

        // Let the native player reach the real clip end. Poll the published
        // state instead of assuming a fixed sleep makes playback finish.
        voice.seek(clip.duration - 0.25)
        let deadline = ContinuousClock.now + .seconds(5)
        while voice.playing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        expect(playing: false)
        XCTAssertEqual(voice.elapsed, clip.duration, accuracy: 0.05)
        XCTAssertTrue(voice.error.isEmpty)
        voice.togglePlay()
        expect(playing: true)
        voice.pause()
        expect(playing: false)
        XCTAssertEqual(board.blocks.first(where: { $0.id == item.id })?.recording?.clips.first?.audio, clip.audio)
    }
}

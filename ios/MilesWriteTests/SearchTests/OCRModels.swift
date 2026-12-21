import PencilKit
import XCTest
@testable import MilesWrite

extension SearchTests {
    func testRuntimeDeadlineCannotEvictReenteredOrOverlappingUsers() {
        var state = SearchRuntimeUse()
        let firstIdle = state.generation
        state.enter()
        state.enter()
        let busyTicket = state.generation
        state.leave()
        XCTAssertFalse(state.canRetire(busyTicket))
        state.leave()
        XCTAssertFalse(state.canRetire(firstIdle))
        state.invalidate() // rescheduling the deadline supersedes any queued callback
        let latest = state.generation
        XCTAssertFalse(state.canRetire(busyTicket))
        XCTAssertTrue(state.canRetire(latest))
        state.enter()
        state.leave()
        XCTAssertFalse(state.canRetire(latest))
    }

    func testOCRDownloadSessionsAreAnonymousAndBoundToOneInstallAndOrigin() {
        var first = SearchAsset.DownloadSessions()
        var next = SearchAsset.DownloadSessions()
        defer { first.invalidate(); next.invalidate() }
        let upstream = first.session(upstream: true)
        let mirror = first.session(upstream: false)
        XCTAssertTrue(upstream === first.session(upstream: true))
        XCTAssertTrue(mirror === first.session(upstream: false))
        XCTAssertFalse(upstream === mirror)
        XCTAssertFalse(upstream === next.session(upstream: true))
        XCTAssertFalse(mirror === next.session(upstream: false))
        for (session, timeout) in [(upstream, 15.0), (mirror, 45.0)] {
            let config = session.configuration
            XCTAssertNil(config.httpCookieStorage)
            XCTAssertFalse(config.httpShouldSetCookies)
            XCTAssertNil(config.urlCredentialStorage)
            XCTAssertNil(config.urlCache)
            XCTAssertEqual(config.timeoutIntervalForRequest, timeout)
            XCTAssertEqual(config.timeoutIntervalForResource, 300)
        }
    }

    func testPinnedPaddleOriginsAndRedirectBoundaries() throws {
        for model in [SearchModel.small, .medium, .quality] {
            for file in SearchAsset.suite(model) {
                let origin = try XCTUnwrap(file.upstream)
                XCTAssertEqual(origin.url.host, "huggingface.co")
                XCTAssertTrue(origin.url.path.hasPrefix("/PaddlePaddle/"))
                XCTAssertFalse(origin.url.path.contains("/main/"))
                if file.name.hasSuffix(".onnx") {
                    XCTAssertEqual(origin.bytes, file.bytes)
                    XCTAssertNil(origin.yamlHash)
                } else {
                    XCTAssertNotNil(origin.yamlHash)
                    XCTAssertThrowsError(try SearchAsset.canonicalDictionary(Data("corrupt".utf8), hash: origin.yamlHash!))
                }
            }
        }
        XCTAssertTrue(SearchAsset.permitsRedirect(URL(string: "https://us.aws.cdn.hf.co/file")!))
        for url in ["https://cdn.hf.co.example.invalid/file", "https://huggingface.co:88/file",
                    "http://huggingface.co/file", "https://example.invalid"] {
            XCTAssertFalse(SearchAsset.permitsRedirect(URL(string: url)!))
        }
    }

    func testPaddleCTCAndDetectorEdges() throws {
        let scores: [Float] = [0.01,0.8,0.19, 0.01,0.85,0.14, 1,0,0, 0.1,0.9,0]
        let dictionary = ["","甲","乙"]
        let (word, alternatives) = try PaddleSearch.decode(scores, dictionary: dictionary)
        XCTAssertEqual(word, "甲甲")
        XCTAssertEqual(alternatives, ["乙甲"])
        try scores.withUnsafeBufferPointer {
            let native = UnsafeRawBufferPointer($0)
            let storage = UnsafeMutableRawPointer.allocate(byteCount: native.count + 1,
                                                          alignment: MemoryLayout<Float>.alignment)
            defer { storage.deallocate() }
            let shifted = storage.advanced(by: 1)
            shifted.copyMemory(from: try XCTUnwrap(native.baseAddress), byteCount: native.count)
            let decoded = try PaddleSearch.decodeScores(.init(start: shifted, count: native.count), dictionary: dictionary)
            XCTAssertEqual(decoded.text, word)
            XCTAssertEqual(decoded.alternatives, alternatives)
            XCTAssertEqual(decoded.confidence.bitPattern, ((Float(0.8) + Float(0.9)) / 2).bitPattern)
            XCTAssertThrowsError(try PaddleSearch.decodeScores(.init(start: shifted, count: native.count - 1),
                                                               dictionary: dictionary))
            XCTAssertThrowsError(try PaddleSearch.decodeScores(
                .init(start: shifted, count: native.count - MemoryLayout<Float>.stride), dictionary: dictionary))
        }
        XCTAssertTrue(BoardSearchIndex.near("计算方法", "记算方"))
        XCTAssertFalse(BoardSearchIndex.near("计算方法", "记算"))
        var map = [Float](repeating: 0, count: 32 * 16)
        for row in 0..<8 {
            for x in 0..<3 { map[row * 32 + x] = 0.9 }
            for x in 29..<32 { map[row * 32 + x] = 0.95 }
        }
        XCTAssertEqual(PaddleSearch.regions(map, width: 32, height: 16).count, 2)
    }

    func testManagedPacksRequireMatchingTeamVersionAndCompiledDigest() throws {
        let asset = try XCTUnwrap(SearchAsset.suite(.small).last)
        let id = OCRPackCatalog.packID(asset), team = "A1B2C3D4E5"
        let catalog = OCRPackCatalog(teamID: team, versions: [id: 1])
        XCTAssertTrue(catalog.valid(for: team))
        XCTAssertFalse(catalog.valid(for: "Z1B2C3D4E5"))
        XCTAssertFalse(OCRPackCatalog(teamID: team, versions: ["../file": 1]).valid(for: team))
        XCTAssertFalse(OCRPackCatalog(teamID: team, versions: [id: 0]).valid(for: team))
        XCTAssertEqual(catalog.version(for: asset), 1)
        XCTAssertNil(catalog.version(for: SearchAsset(name: asset.name, bytes: asset.bytes, digest: "other")))
    }

    func testManagedPackStagingNeverReplacesCacheWithUnverifiedOrTrailingBytes() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appending(path: "input")
        let dest = folder.appending(path: "model")
        let asset = SearchAsset(name: "model", bytes: 3, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        func install(_ value: String) throws {
            try Data(value.utf8).write(to: file)
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            try OCRPackStaging.install(input, asset: asset, in: folder)
        }
        try Data("old".utf8).write(to: dest)
        for bad in ["ab", "xyz", "abcd"] {
            XCTAssertThrowsError(try install(bad))
            XCTAssertEqual(try Data(contentsOf: dest), Data("old".utf8))
            XCTAssertFalse(fm.fileExists(atPath: folder.appending(path: ".ocr-managed.part").path))
        }
        try install("abc")
        XCTAssertEqual(try Data(contentsOf: dest), Data("abc".utf8))
    }

    func testSearchAssetRejectsCorruption() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let ref = SearchAsset(name: "test.json", bytes: 3,
                              digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data("abc".utf8).write(to: file)
        XCTAssertTrue(try ref.verified(file))
        try Data("abd".utf8).write(to: file)
        XCTAssertFalse(try ref.verified(file))
    }

    func testFinishedDownloadHandsOffOnlyToItsLiveConsumer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "download"), target = folder.appending(path: "staging")
        let bytes = Data([1, 2, 3])
        let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        try bytes.write(to: input)
        try SearchAsset.stageDownload(input, at: target, continuation: continuation)
        continuation.finish()
        var signals = 0
        for try await _ in stream { signals += 1 }
        XCTAssertEqual(signals, 1)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        try FileManager.default.removeItem(at: target)

        // Cancel the consumer before a system delegate returns its temp file.
        let (retiring, late) = AsyncThrowingStream<Void, Error>.makeStream()
        let consumer = Task { for try await _ in retiring {} }
        consumer.cancel()
        _ = await consumer.result
        try bytes.write(to: input)
        try SearchAsset.stageDownload(input, at: target, continuation: late)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
    }

    func testTransferRateFollowsReceivedBytesAndStopsWhenStalled() throws {
        var meter = SearchTransferMeter()
        meter.time = 100
        XCTAssertNil(meter.sample(100, at: 100.1))
        XCTAssertEqual(try XCTUnwrap(meter.sample(125, at: 100.5)), 250)
        XCTAssertEqual(try XCTUnwrap(meter.sample(625, at: 100.75)), 2_000)
        XCTAssertNil(meter.sample(625, at: 101))
        let transfer = SearchTransfer(phase: .downloading, received: 625, total: 2500,
                                      bytesPerSecond: 2000, sampledAt: 100.75)
        XCTAssertEqual(transfer.fraction, 0.25)
        XCTAssertEqual(transfer.speed(at: 101), 2_000)
        XCTAssertEqual(transfer.speed(at: 103), 0)
        XCTAssertEqual(SearchTransfer.size(2_000), "2.0 KB")
        XCTAssertEqual(SearchTransfer.size(159_859_567), "159.86 MB")
    }
}

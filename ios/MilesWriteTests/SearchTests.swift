import PencilKit
import XCTest
@testable import MilesWrite

final class SearchTests: XCTestCase {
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
        for file in SearchAsset.suite(.temporal).suffix(2) {
            let origin = try XCTUnwrap(file.upstream)
            XCTAssertEqual(origin.url.host, "raw.githubusercontent.com")
            XCTAssertEqual(origin.url.lastPathComponent, file.name)
            XCTAssertEqual(origin.bytes, file.bytes)
        }
        XCTAssertTrue(SearchAsset.permitsRedirect(URL(string: "https://us.aws.cdn.hf.co/file")!))
        for url in ["https://cdn.hf.co.example.invalid/file", "https://huggingface.co:88/file",
                    "http://huggingface.co/file", "https://example.invalid"] {
            XCTAssertFalse(SearchAsset.permitsRedirect(URL(string: url)!))
        }
    }

    func testTimingLearnsBoundedRelativeTimeAndIgnoresInvalidStrokes() {
        let points = (0...20).map { i -> InkSample in
            let t = Double(i) / 20
            return InkSample(point: CGPoint(x: 100 * t * t, y: 10), time: t,
                             force: 1, altitude: 1, azimuth: 0, roll: 0)
        }
        var timing = InkTiming()
        XCTAssertFalse(timing.update([]))
        XCTAssertFalse(timing.update(Array(points.reversed())))
        XCTAssertEqual(timing.adjustment(12), 0)
        for _ in 0..<90 { XCTAssertTrue(timing.update(points)) }
        XCTAssertEqual(timing.count, 64)
        XCTAssertGreaterThan(timing.adjustment(12), 0)
        XCTAssertLessThanOrEqual(timing.adjustment(12), 0.04)
    }

    func testAutomaticExemplarsAreBoundedAndManualCorrectionsWin() throws {
        var profile = InkCorrections()
        for i in 0..<320 {
            let value = Data([UInt8(i / 256), UInt8(i % 256)] + Array(repeating: 12, count: 6))
            profile.sample(value, label: "甲", confirmed: false)
        }
        XCTAssertEqual(profile.automaticCount, 256)
        let key = Data(repeating: 240, count: 8)
        XCTAssertTrue(profile.sample(key, label: "尔", confirmed: false))
        XCTAssertFalse(profile.sample(key, label: "你", confirmed: false))
        XCTAssertEqual(profile.match(key), "尔")
        XCTAssertNil(profile.match(key, allowAutomatic: false))
        XCTAssertTrue(profile.sample(key, label: "你", confirmed: true))
        XCTAssertEqual(profile.match(key), "你")
        profile.remember(key, as: "好")
        XCTAssertEqual(profile.match(key), "好")
        XCTAssertEqual(profile.match(key, allowAutomatic: false), "好")
    }

    func testClearingSamplesRemovesOnlyCurrentWorkspace() async throws {
        let a = UUID().uuidString, b = UUID().uuidString
        let worker = BoardSearchIndex()
        for space in [a, b] {
            var hints = InkCorrections()
            hints.sample(Data(repeating: 5, count: 8), label: "人", confirmed: true)
            try hints.write(InkCorrections.file(workspace: space))
            try InkCorrections.save(InkTiming(), to: InkTiming.file(workspace: space))
        }
        try await worker.resetCorrections(workspace: a)
        XCTAssertFalse(FileManager.default.fileExists(atPath: InkTiming.file(workspace: a).path))
        XCTAssertEqual(InkCorrections.read(InkCorrections.file(workspace: a)).automaticCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: InkTiming.file(workspace: b).path))
        XCTAssertEqual(InkCorrections.read(InkCorrections.file(workspace: b)).automaticCount, 1)
        try await worker.resetCorrections(workspace: b)
    }

    func testFoldAndLongMixedText() {
        let query = BoardSearchIndex.fold("ABC测试")
        let body = String(repeating: "x", count: 1021) + "Ａｂｃ 測\n試"
        XCTAssertEqual(query, BoardSearchIndex.fold("ＡＢＣ測 試"))
        let snippet = BoardSearchIndex.excerpt(body, matching: query)
        XCTAssertTrue(snippet?.contains("Ａｂｃ") == true)
        XCTAssertNil(BoardSearchIndex.excerpt(body, matching: "none"))
    }

    func testBlockAndBookLocations() throws {
        let book = BoardBlock(kind: .epub, frame: CGRect(x: 100, y: 120, width: 300, height: 200),
                              text: "one\u{c}two", notes: [1: "memo"])
        let sheet = BoardBlock(kind: .sheet, rows: [["item", "price"], ["rice", "12"]])
        let entries = try BoardSearchIndex.entries(Board(blocks: [book, sheet]))
        let chapter = try XCTUnwrap(entries.first { $0.text == "two" })
        XCTAssertEqual(chapter.point, CGPoint(x: 250, y: 220))
        XCTAssertEqual(chapter.block, book.id)
        XCTAssertEqual(chapter.page, 1)
        XCTAssertEqual(entries.first { $0.text == "memo" }?.page, 1)
        XCTAssertEqual(entries.first { $0.text.contains("rice") }?.block, sheet.id)
    }

    func testNoVisionForBlankBoardAndNoArchivedResults() async throws {
        let archived = Notebook(id: UUID(), name: "hidden", filename: UUID().uuidString, archived: true)
        let matches = try await BoardSearchIndex.shared.search(archived, query: "hidden", recognize: false, limit: 5)
        XCTAssertTrue(matches.isEmpty)
        XCTAssertTrue(BoardSearchIndex.inkTiles(PKDrawing()).isEmpty)
    }

    func testCacheReplacedOnAtomicSave() async throws {
        let id = UUID()
        let book = Notebook(id: id, name: "board", filename: id.uuidString + ".mwpk")
        defer { try? FileManager.default.removeItem(at: book.store.url) }
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "before")]))
        let worker = BoardSearchIndex()
        let before = try await worker.search(book, query: "before", recognize: false, limit: 5)
        XCTAssertEqual(before.count, 1)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "after")]))
        let after = try await worker.search(book, query: "after", recognize: false, limit: 5)
        XCTAssertEqual(after.count, 1)
        let removed = try await worker.search(book, query: "before", recognize: false, limit: 5)
        XCTAssertTrue(removed.isEmpty)
    }

    func testPaddleCTCAndDetectorEdges() throws {
        let scores: [Float] = [0.01,0.8,0.19, 0.01,0.85,0.14, 1,0,0, 0.1,0.9,0]
        let (word, alternatives) = try PaddleSearch.decode(scores, dictionary: ["","甲","乙"])
        XCTAssertEqual(word, "甲甲")
        XCTAssertEqual(alternatives, ["乙甲"])
        XCTAssertTrue(BoardSearchIndex.near("计算方法", "记算方"))
        XCTAssertFalse(BoardSearchIndex.near("计算方法", "记算"))
        var map = [Float](repeating: 0, count: 32 * 16)
        for row in 0..<8 {
            for x in 0..<3 { map[row * 32 + x] = 0.9 }
            for x in 29..<32 { map[row * 32 + x] = 0.95 }
        }
        XCTAssertEqual(PaddleSearch.regions(map, width: 32, height: 16).count, 2)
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

    func testLassoKeepsOnlySelectedInkAndPreservesSource() async throws {
        func stroke(_ x: Int) -> PKStroke {
            let points = (0...4).map { n -> PKStrokePoint in
                let p = CGPoint(x: x + n, y: n + 4)
                return PKStrokePoint(location: p, timeOffset: Double(n) / 120,
                    size: CGSize(width: 2, height: 2), opacity: 1, force: 0.5, azimuth: 0, altitude: 1.2)
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            return PKStroke(ink: PKInk(.pen, color: .black), path: path)
        }
        let drawing = PKDrawing(strokes: [stroke(10), stroke(300)])
        let box = CGRect(x: 0, y: 0, width: 80, height: 50)
        let selected = BoardSearchIndex.selection(drawing, rect: box)
        XCTAssertEqual(selected.strokes.count, 1)
        XCTAssertTrue(selected.bounds.midX < 20)
        XCTAssertEqual(drawing.strokes.count, 2)
        let empty = try await BoardSearchIndex.shared.transcribe(drawing, rect: box.offsetBy(dx: 90, dy: 0), model: .small)
        XCTAssertEqual(empty, "")
    }

    func testFirstSearchUsesSmallAndInactiveSearchIsTextOnly() {
        XCTAssertEqual(SearchModel.initial, .small)
        XCTAssertEqual(SearchModel.passes(enabled: false, paused: false), [false])
        XCTAssertEqual(SearchModel.passes(enabled: false, paused: true), [false])
        XCTAssertEqual(SearchModel.passes(enabled: true, paused: true), [false])
        XCTAssertEqual(SearchModel.passes(enabled: true, paused: false), [false, true])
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

    func testEnhancedFilesAndWholeLineReview() {
        let suite = SearchAsset.suite(.quality)
        XCTAssertEqual(suite.map(\.name), ["medium.json", "medium-det.onnx", "medium.onnx", "small.onnx"])
        XCTAssertEqual(suite.reduce(0) { $0 + $1.bytes }, 159_859_567)
        XCTAssertEqual(suite[2].digest, SearchAsset.suite(.medium)[2].digest)
        XCTAssertEqual(suite[3].digest, SearchAsset.suite(.small)[2].digest)
        XCTAssertTrue(SearchAsset.suite(.vision).isEmpty)

        let primary = PaddleSearch.Reading("中因文字", alternatives: [], confidence: 0.68)
        let reviewer = PaddleSearch.Reading("中国文字", alternatives: ["中国交字"], confidence: 0.95)
        XCTAssertEqual(primary.reviewed(by: reviewer).text, "中国文字")
        XCTAssertTrue(primary.reviewed(by: reviewer).alternatives.contains("中因文字"))
        XCTAssertEqual(reviewer.reviewed(by: primary).text, "中国文字")
        let truncated = PaddleSearch.Reading("中", alternatives: [], confidence: 0.99)
        XCTAssertEqual(primary.reviewed(by: truncated).text, "中因文字")
    }

    func testPaddleSmallRealDetectionAndRecognition() async throws {
        let result = try await readSample("12345678", using: .small)
        let digits = result.filter { $0.isNumber }
        XCTAssertTrue(digits.contains("12345678"), "PP-OCRv6 Small returned \(result)")
    }

    func testPaddleMediumRealChineseRecognition() async throws {
        let result = try await readSample("中国文字", using: .medium)
        let compact = result.filter { !$0.isWhitespace }
        XCTAssertTrue(compact.contains("中国文字"), "PP-OCRv6 Medium returned \(result)")
    }

    func testPaddleEnhancedRealChineseRecognitionAndVerifiedReuse() async throws {
        let result = try await readSample("中国文字", using: .quality)
        XCTAssertTrue(result.filter { !$0.isWhitespace }.contains("中国文字"), "PP-OCRv6 Enhanced returned \(result)")
        try await SearchAsset.download(.quality) { transfer in
            XCTAssertEqual(transfer.phase, .checking, "A verified cache must not trigger a new transfer")
        }
    }

    func testTemporalSuiteReusesSmallAndRecognitionStaysOptIn() {
        let small = SearchAsset.suite(.small)
        let suite = SearchAsset.suite(.temporal)
        XCTAssertEqual(Array(suite.prefix(3)).map(\.digest), small.map(\.digest))
        XCTAssertEqual(suite.suffix(2).reduce(0) { $0 + $1.bytes }, 1_384_031)
        XCTAssertEqual(suite.suffix(2).map(\.name), ["hanzi-v1.mwt", "notation-v1.mwt"])
        XCTAssertEqual(SearchModel.initial, .small)
        XCTAssertTrue(SearchAsset.suite(.vision).isEmpty)
    }

    func testTemporalLocalCorrectionsAreScopedAndRequireAlignedCharacters() throws {
        typealias P = SearchTemporal.Point
        let a = SearchTemporal.signature([[P(0, 0, 0), P(80, 100, 0.2)]])
        let scaled = SearchTemporal.signature([[P(30, 25, 0), P(190, 225, 1.4)]])
        let reversed = SearchTemporal.signature([[P(80, 100, 0), P(0, 0, 0.2)]])
        XCTAssertEqual(a, scaled)
        XCTAssertNotEqual(a, reversed)
        let draft = InkTranscript(lines: [.init(text: "九", choices: ["几"], signatures: [a])])
        XCTAssertTrue(draft.changedGlyphs("九").isEmpty)
        XCTAssertTrue(draft.changedGlyphs("九十").isEmpty)
        let changes = draft.changedGlyphs("几")
        XCTAssertEqual(changes.count, 1)
        var mine = InkCorrections()
        for (key, corrected) in changes { mine.remember(key, as: corrected) }
        XCTAssertEqual(mine.match(scaled), "几")
        XCTAssertNil(mine.match(reversed))
        XCTAssertNil(InkCorrections().match(scaled))
        XCTAssertNotEqual(InkCorrections.file(workspace: "test"), InkCorrections.file(workspace: ""))
        let url = InkCorrections.file(workspace: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try mine.write(url)
        XCTAssertEqual(InkCorrections.read(url).match(a), "几")
    }

    // Public weights and synthetic coordinates. No user's notes enter this test.
    func testRealTemporalWeightsRecognizeChineseMathAndLetter() async throws {
        try await SearchAsset.download(.temporal) { _ in }
        let suite = SearchAsset.suite(.temporal)
        let reader = try SearchTemporal(hanzi: suite[3].url, notation: suite[4].url)
        typealias P = SearchTemporal.Point
        let middle = [
            [P(10, 30, 0), P(10, 60, 1)],
            [P(10, 30, 2), P(90, 30, 3), P(90, 60, 4)],
            [P(10, 60, 5), P(90, 60, 6)],
            [P(50, 0, 7), P(50, 100, 8)]
        ]
        let word = [
            [P(44, 4, 0), P(55, 18, 1)],
            [P(10, 35, 2), P(86, 30, 3)],
            [P(62, 34, 4), P(50, 60, 5), P(10, 96, 6)],
            [P(22, 52, 7), P(50, 73, 8), P(90, 95, 9)]
        ]
        XCTAssertEqual(reader.chinese(SearchTemporal.signature(middle)).first?.text, "中")
        XCTAssertEqual(reader.chinese(SearchTemporal.signature(word)).first?.text, "文")
        let plus = [[P(0, 5, 0), P(9, 5, 1)], [P(5, 0, 2), P(5, 9, 3)]]
        XCTAssertEqual(reader.notation(plus, mode: .math).first?.text, "+")
        let letter = [[P(0, 9, 0), P(5, 0, 1), P(9, 9, 2)], [P(2, 7, 3), P(6, 7, 4)]]
        XCTAssertEqual(reader.notation(letter, mode: .latin).first?.text, "A")

        let strokes = middle.map { trace -> PKStroke in
            let points = trace.map { p in
                PKStrokePoint(location: CGPoint(x: p.x, y: p.y), timeOffset: p.t * 0.01,
                              size: CGSize(width: 3, height: 3), opacity: 1, force: 0.5, azimuth: 0, altitude: 1.4)
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            return PKStroke(ink: PKInk(.pen, color: .black), path: path)
        }
        let drawing = PKDrawing(strokes: strokes)
        let authored = strokes.map { PKStroke(ink: $0.ink, path: $0.path,
            mask: UIBezierPath(rect: $0.renderBounds), randomSeed: PKStroke.milesSolidSeed) }
        let row = PaddleSearch.Line(bounds: drawing.bounds, strokes: authored, last: 0)
        let merged = try reader.fuse(row, image: "牛", confidence: 0.99, mode: .hanzi, personal: InkCorrections())
        XCTAssertEqual(merged.text, "中")
        XCTAssertTrue(merged.alternatives.contains("牛"))
        var personal = InkCorrections()
        personal.remember(try XCTUnwrap(merged.signatures.first), as: "申")
        let corrected = try reader.fuse(row, image: "中", confidence: 0.99, mode: .mixed, personal: personal)
        XCTAssertEqual(corrected.text, "申")
        var automatic = InkCorrections()
        automatic.sample(try XCTUnwrap(merged.signatures.first), label: "申", confirmed: true)
        let uncertain = try reader.fuse(row, image: "中", confidence: 0.4, mode: .mixed, personal: automatic)
        XCTAssertEqual(uncertain.text, "申")
        let certain = try reader.fuse(row, image: "中", confidence: 0.98, mode: .mixed, personal: automatic)
        XCTAssertEqual(certain.text, "中")
        let engine = try PaddleSearch(.temporal)
        let recognized = try engine.recognizeInk(drawing, mode: .hanzi)
        XCTAssertEqual(recognized.map(\.text).joined(), "中")
    }

    // Downloads only the public model weights. Input is a generated, local test page.
    private func readSample(_ text: String, using model: SearchModel) async throws -> String {
        try await SearchAsset.download(model) { _ in }
        let engine = try PaddleSearch(model)
        let size = CGSize(width: 520, height: 140)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(bounds)
            (text as NSString).draw(at: CGPoint(x: 40, y: 20), withAttributes: [
                .font: UIFont.systemFont(ofSize: 78, weight: .medium), .foregroundColor: UIColor.black
            ])
        }
        let output = try engine.scan(XCTUnwrap(image.cgImage), frame: CGRect(origin: .zero, size: size))
        return output.map(\.text).joined()
    }
}

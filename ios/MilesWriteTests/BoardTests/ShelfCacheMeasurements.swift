import Darwin
import os
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

/// Isolate the shelf worker from scrolling and layout. Wall time includes the
/// actor hop, CPU covers this process, and footprint is sampled after each call.
@MainActor
private final class ShelfCacheSamples {
    private struct Row: Encodable {
        let phase: String
        let index: Int
        let elapsedMS: Double
        let cpuMS: Double?
        let footprintMB: Double?
        let cache: ShelfThumbnailMetrics
    }

    private var rows = [Row]()
    private let info = ProcessInfo.processInfo

    func read(_ worker: ShelfThumbnailWorker, _ book: Notebook, _ phase: String,
              index: Int = 0, dark: Bool = false) async throws -> (UIImage?, ShelfThumbnailMetrics) {
        let meter = OSAllocatedUnfairLock(initialState: ShelfThumbnailMetrics())
        let cpu = Darwin.clock()
        let start = info.systemUptime
        let image = try await ShelfThumbnailMetrics.$meter.withValue(meter) {
            try await worker.image(for: book, dark: dark)
        }
        let elapsed = (info.systemUptime - start) * 1000
        let end = Darwin.clock(), unavailable = clock_t(truncatingIfNeeded: -1)
        let metrics = meter.withLock { $0 }
        rows.append(Row(phase: phase, index: index, elapsedMS: elapsed,
                        cpuMS: end >= cpu && cpu != unavailable && end != unavailable
                            ? Double(end - cpu) * 1000 / Double(CLOCKS_PER_SEC) : nil,
                        footprintMB: PerformanceDiagnostics.memoryMB(), cache: metrics))
        // All fixtures are valid and within budget. Check work accounting, never speed.
        if metrics.lookup == .exact || metrics.lookup == .carried {
            XCTAssertEqual(metrics.baseReadBytes + metrics.journalReadBytes, 0, phase)
            XCTAssertEqual(metrics.baseDecodes + metrics.journalDecodes, 0, phase)
            XCTAssertEqual(metrics.encodedInkBytes, 0, phase)
        } else {
            XCTAssertEqual(metrics.baseDecodes, 1, phase)
            XCTAssertGreaterThan(metrics.baseReadBytes, 0, phase)
        }
        return (image, metrics)
    }

    func report(in test: XCTestCase, fixture: String) throws {
        #if targetEnvironment(simulator)
        let target = "simulator"
        #else
        let target = "device"
        #endif
        let environment = "\(target) Debug iOS-\(UIDevice.current.systemVersion)"
        let header = "native-shelf-cache-v1 \(environment) \(fixture) n=\(rows.count)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        print(header, "lowPower=\(info.isLowPowerModeEnabled) thermal=\(info.thermalState.rawValue)")
        for (phase, group) in Dictionary(grouping: rows, by: \.phase).sorted(by: { $0.key < $1.key }) {
            let times = group.map(\.elapsedMS)
            let exact = group.filter { $0.cache.lookup == .exact }.count
            let carried = group.filter { $0.cache.lookup == .carried }.count
            let decoded = group.reduce(0) { $0 + $1.cache.baseDecodes + $1.cache.journalDecodes }
            print("shelf-cache-summary \(phase) n=\(group.count) exact=\(exact) carried=\(carried) " +
                  "decodes=\(decoded) minMS=\(times.min() ?? 0) maxMS=\(times.max() ?? 0)")
        }
        for line in lines { print("native-shelf-cache-v1 \(line)") }
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = header + ".jsonl"
        attachment.lifetime = .keepAlways
        test.add(attachment)
    }
}

extension BoardTests {
    @MainActor
    func testShelfCacheSeparatesNotebookWorkspaceAppearanceAndReopen() async throws {
        let worker = ShelfThumbnailWorker(), samples = ShelfCacheSamples()
        let book = shelfBook()
        try store.save(Board(drawing: sample()))
        let files = try store.journalFiles()
        let (first, cold) = try await samples.read(worker, book, "cold")
        let cover = try XCTUnwrap(first)
        XCTAssertEqual(cold.lookup, .miss)
        XCTAssertGreaterThan(cold.encodedInkBytes, 0)
        XCTAssertEqual(UInt64(cold.baseReadBytes), files.base?.size)

        let (again, warm) = try await samples.read(worker, book, "unchanged")
        // NSCache may evict even a single value under pressure.
        if warm.lookup != .miss { XCTAssertEqual(warm.lookup, .exact) }
        XCTAssertEqual(again === cover, warm.lookup == .exact)
        XCTAssertEqual(try XCTUnwrap(again?.pngData()), try XCTUnwrap(cover.pngData()))

        let (dark, night) = try await samples.read(worker, book, "appearance", dark: true)
        XCTAssertEqual(night.lookup, .miss)
        XCTAssertNotEqual(try XCTUnwrap(dark?.pngData()), try XCTUnwrap(cover.pngData()))

        var other = book
        other.id = UUID()
        let (distinct, identity) = try await samples.read(worker, other, "different-book")
        XCTAssertEqual(identity.lookup, .miss)
        XCTAssertFalse(try XCTUnwrap(distinct) === cover)

        // A hard link makes every version field identical across two roots.
        // Only the path distinguishes this fixture from the original notebook.
        var alternate = book
        alternate.directory = book.directory.appending(path: "second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: alternate.directory, withIntermediateDirectories: false)
        try FileManager.default.linkItem(at: store.url, to: alternate.store.url)
        XCTAssertEqual(try BoardFileVersion(alternate), try BoardFileVersion(book))
        let (separate, workspace) = try await samples.read(worker, alternate, "different-workspace")
        XCTAssertEqual(workspace.lookup, .miss)
        XCTAssertFalse(try XCTUnwrap(separate) === cover)

        let (fresh, reopen) = try await samples.read(ShelfThumbnailWorker(), book, "new-grid")
        XCTAssertEqual(reopen.lookup, .miss)
        XCTAssertFalse(try XCTUnwrap(fresh) === cover)
        XCTAssertEqual(try XCTUnwrap(fresh?.pngData()), try XCTUnwrap(cover.pngData()))
        XCTAssertEqual(try store.journalFiles(), files)
        try samples.report(in: self, fixture: "isolation")
    }

    @MainActor
    func testShelfInvalidatesInkAndReadsOnlyTheMatchingJournal() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker(), samples = ShelfCacheSamples()
        let base = try store.save(Board.notebook())
        let (empty, _) = try await samples.read(worker, book, "empty")
        XCTAssertNil(empty)
        let (cached, _) = try await samples.read(worker, book, "repeat-empty")
        XCTAssertNil(cached)
        var renamed = book
        renamed.name = "New title"
        let (blank, carried) = try await samples.read(worker, renamed, "rename-blank")
        XCTAssertNil(blank)
        if carried.lookup != .miss { XCTAssertEqual(carried.lookup, .carried) }
        var front = sample().strokes[0]
        front.transform = CGAffineTransform(translationX: 120 - front.renderBounds.midX, y: 120 - front.renderBounds.midY)
        let journal = try store.saveSuffix([front], zoom: 1, center: .zero, base: base)
        let (drawn, appended) = try await samples.read(worker, renamed, "visible-append")
        XCTAssertNotNil(drawn)
        if appended.lookup != .miss { XCTAssertEqual(appended.lookup, .invalidated) }
        XCTAssertEqual(appended.journalDecodes, 1)
        XCTAssertEqual(UInt64(appended.journalReadBytes), journal.suffix?.size)
        XCTAssertEqual(try store.journalFiles(), journal)
        let replaced = try store.saveSuffix([front], zoom: 1, center: .zero, base: UUID())
        let (rejected, stale) = try await samples.read(worker, renamed, "stale-baseline")
        XCTAssertNil(rejected)
        XCTAssertEqual(stale.baseDecodes, 1)
        XCTAssertEqual(stale.journalDecodes, 0)
        XCTAssertEqual(UInt64(stale.journalReadBytes), replaced.suffix?.size)
        XCTAssertEqual(try store.journalFiles(), replaced)
        try samples.report(in: self, fixture: "journal")
    }

    @MainActor
    func testShelfCacheMeasures104PagedNotebooksAcrossVisibleRechecksAndRevisits() async throws {
        let samples = ShelfCacheSamples(), worker = ShelfThumbnailWorker()
        var note = Board.notebook()
        let pages = NotePages(sheets: (0..<16).map { _ in NotePages.Sheet() })
        note.pages = pages
        let ink = PKInk(.pen, color: .black)
        let points = (0..<12).map { i in
            PKStrokePoint(location: CGPoint(x: i * 3, y: i % 3), timeOffset: Double(i) / 120,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
        }
        note.drawing = PKDrawing(strokes: (0..<64).map { index in
            let page = pages.frame(index / 4)
            let position = CGAffineTransform(translationX: page.midX, y: page.midY + CGFloat(index % 4) * 32)
            let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(index)))
            return PKStroke(ink: ink, path: path, transform: position, mask: nil, randomSeed: UInt32(index + 1))
        })
        try store.save(note)
        let template = try Data(contentsOf: store.url)
        let root = store.url.deletingLastPathComponent()
        let books = try (0..<104).map { _ in
            let id = UUID()
            let book = Notebook(id: id, name: "Sample", filename: id.uuidString + ".mwpk", directory: root)
            try template.write(to: book.store.url, options: .withoutOverwriting)
            return book
        }

        // Eight visible cells at a time. Model the worker calls for a shared
        // directory revision without depending on OS notification coalescing.
        for start in stride(from: 0, to: books.count, by: 8) {
            for phase in ["first-pass", "visible-recheck"] {
                for index in start..<(start + 8) {
                    let (cover, sample) = try await samples.read(worker, books[index], phase, index: index)
                    XCTAssertNotNil(cover)
                    if phase == "first-pass" { XCTAssertEqual(sample.lookup, .miss) }
                }
            }
        }
        for index in books.indices.reversed() {
            let (cover, _) = try await samples.read(worker, books[index], "revisit", index: index)
            XCTAssertNotNil(cover)
        }
        try samples.report(in: self, fixture: "104-books-16-pages-64-strokes")
    }
}

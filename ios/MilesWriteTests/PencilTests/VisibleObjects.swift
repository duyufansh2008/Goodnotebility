import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testViewportRetainsVisibleHostsAndUnloadsFilteredAndDistantObjects() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        // Exercise both the linear candidate list and the spatial index.
        for count in [0, 40] {
            let board = makeBoard(root.appending(path: "\(count).mwpk"))
            XCTAssertTrue(board.ready)
            let point = board.boardCenter
            let frame = CGRect(x: point.x - 130, y: point.y - 90, width: 260, height: 180)
            let paper = CGRect(origin: .zero, size: frame.size)
            let data = UIGraphicsPDFRenderer(bounds: paper).pdfData { renderer in
                renderer.beginPage()
                renderer.cgContext.fill(paper)
            }
            let pdf = BoardBlock(kind: .pdf, frame: frame, data: data, pdfSizes: [frame.size])
            let card = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "4 + 7", reason: "", solution: "11")
            let face = BoardBlock(id: card.faceID, kind: .text, frame: frame)
            let draft = BoardBlock(kind: .recording, frame: frame)
            let far = BoardBlock(kind: .text, frame: frame.offsetBy(dx: board.visible.width + 1800, dy: 0), text: "Second")
            let others = (0..<count).map { i in
                BoardBlock(kind: .text, frame: frame.offsetBy(dx: 20000, dy: CGFloat(i * 220)))
            }
            board.setContents([pdf, face, far] + others, drawing: PKDrawing())
            board.displayQuestions([card], matching: nil)
            board.showRecordingDraft(draft)

            @MainActor func host(_ id: String) -> UIHostingController<BlockLayer>? {
                board.children.compactMap { $0 as? UIHostingController<BlockLayer> }.first { $0.rootView.item.id == id }
            }
            let page = try XCTUnwrap(board.objects.subviews.compactMap { $0 as? PDFPageTile }.first)
            let question = try XCTUnwrap(host(face.id))
            let recording = try XCTUnwrap(host(draft.id))
            XCTAssertNil(host(far.id))
            XCTAssertEqual(board.hit(point)?.id, draft.id)
            XCTAssertLessThan(page.layer.zPosition, question.view.layer.zPosition)
            XCTAssertLessThan(question.view.layer.zPosition, recording.view.layer.zPosition)
            board.go(to: CGPoint(x: point.x + 12, y: point.y), animated: false)
            board.positionObjects()
            XCTAssertTrue(question === host(face.id))
            XCTAssertTrue(recording === host(draft.id))
            XCTAssertTrue(page.superview === board.objects)
            board.filterQuestions([])
            XCTAssertNil(question.parent)
            XCTAssertNil(host(face.id))
            XCTAssertTrue(recording === host(draft.id))
            board.showRecordingDraft(nil)
            XCTAssertNil(recording.parent)
            XCTAssertEqual(board.hit(point)?.id, pdf.id)

            board.go(to: CGPoint(x: far.frame.midX, y: far.frame.midY), animated: false)
            board.positionObjects()
            let distant = try XCTUnwrap(host(far.id))
            XCTAssertNil(page.superview)
            board.go(to: point, animated: false)
            board.filterQuestions([face.id])
            XCTAssertNil(distant.parent)
            XCTAssertNotNil(host(face.id))
            XCTAssertEqual(board.objects.subviews.filter { $0 is PDFPageTile }.count, 1)
            XCTAssertEqual(board.hit(point)?.id, face.id)
            board.setContents([], drawing: PKDrawing())
            XCTAssertNil(host(face.id))
            XCTAssertFalse(board.objects.subviews.contains { $0 is PDFPageTile })
        }
    }

    @MainActor
    func testViewportDepartureSetsMatchPreviousUnionAcrossStableAndChangingFrames() throws {
        struct Sample: Encodable {
            let mounted, visible, departed, frames, iteration: Int
            let previousMS, currentMS: Double
        }
        let objects: [(Int, BoardBlock)] = (0..<192).map { ($0, BoardBlock(kind: .text)) }
        let cases = [(0, 24, 0), (1, 1, 0), (24, 24, 0), (96, 96, 0), (96, 96, 4), (96, 96, 96), (96, 0, 0)]
        let frames = 32
        var samples = [Sample]()
        for (mounted, visible, shift) in cases {
            let items = Array(objects.dropFirst(shift).prefix(visible))
            var hosts = [String: Int](), pdfs = [String: Int]()
            for (i, item) in objects.prefix(mounted) {
                if i.isMultiple(of: 8) { pdfs[item.id] = i } else { hosts[item.id] = i }
            }
            let expected = Set(objects.prefix(mounted).filter { $0.0 < shift || $0.0 >= shift + visible }.map { $0.1.id })
            XCTAssertEqual(CanvasRenderState.departedIDs(items, hosts: hosts.keys, pdfs: pdfs.keys), expected)

            // Compare ID bookkeeping only, with identical candidates. Count
            // requested removals without timing view teardown or assertions.
            @MainActor func batch(previous: Bool) -> Double {
                let process = ProcessInfo.processInfo
                var removed = 0
                let start = process.systemUptime
                for _ in 0..<frames {
                    if previous {
                        let ids = Set(items.map { $0.1.id })
                        for id in Set(hosts.keys).union(pdfs.keys) where !ids.contains(id) { removed += 1 }
                    } else {
                        for _ in CanvasRenderState.departedIDs(items, hosts: hosts.keys, pdfs: pdfs.keys) { removed += 1 }
                    }
                }
                let elapsed = (process.systemUptime - start) * 1000
                XCTAssertEqual(removed, frames * expected.count)
                return elapsed
            }
            _ = batch(previous: true)
            _ = batch(previous: false)
            for iteration in 1...4 {
                let oldFirst = iteration.isMultiple(of: 2)
                let a = batch(previous: oldFirst)
                let b = batch(previous: !oldFirst)
                samples.append(Sample(mounted: mounted, visible: visible, departed: expected.count,
                                      frames: frames, iteration: iteration, previousMS: oldFirst ? a : b, currentMS: oldFirst ? b : a))
            }
        }
        XCTAssertEqual(CanvasRenderState.departedIDs([], hosts: ["both"], pdfs: ["both"]), ["both"])
        let shared = objects[0], replacement = objects[1]
        XCTAssertTrue(CanvasRenderState.departedIDs([shared, shared], hosts: [shared.1.id], pdfs: [shared.1.id]).isEmpty)
        XCTAssertEqual(CanvasRenderState.departedIDs([replacement], hosts: [shared.1.id],
                                                      pdfs: [shared.1.id, replacement.1.id]), [shared.1.id])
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
        let label = "native-visible-v1 \(target) \(device.model) \(configuration) iOS-\(device.systemVersion) n=\(samples.count)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try samples.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        print(label)
        for line in lines { print("native-visible-v1 \(line)") }
        let attachment = XCTAttachment(string: lines.joined(separator: "\n"))
        attachment.name = label + ".jsonl"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

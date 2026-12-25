import PDFKit
import PencilKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testEditablePDFInkFollowsNativeBrushWidthAndScale() throws {
        // Vary the stored point size independently of the drawing transform.
        // Sample the middle of each horizontal line well clear of its caps.
        let box = CGRect(x: 0, y: 0, width: 240, height: 96)
        let original = UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            context.beginPage()
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(box)
        }
        let file = BoardBlock(kind: .pdf, frame: box, data: original, pdfSizes: [box.size])
        let format = UIGraphicsImageRendererFormat()
        format.scale = 4
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: box.size, format: format)
        let slice = CGRect(x: 120, y: 0, width: 1 / format.scale, height: box.height)
        for ink in [PKInk(.pen, color: .blue), PKInk(.monoline, color: .blue)] {
            for width: CGFloat in [2, 4, 8, 16] {
                let points = (0...18).map { index in
                    PKStrokePoint(location: CGPoint(x: CGFloat(index - 9) * 5, y: 0),
                                  timeOffset: Double(index) / 60, size: CGSize(width: width, height: width),
                                  opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
                }
                let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 1))
                for scale: CGFloat in [0.5, 1, 2] {
                    let transform = CGAffineTransform(translationX: box.midX, y: box.midY)
                        .scaledBy(x: scale, y: scale)
                    let stroke = PKStroke(ink: ink, path: path, transform: transform, mask: nil, randomSeed: 42)
                    let drawing = PKDrawing(strokes: [stroke])
                    let native = renderer.image { context in
                        context.cgContext.setFillColor(UIColor.white.cgColor)
                        context.cgContext.fill(box)
                        drawing.image(from: box, scale: format.scale).draw(in: box)
                    }
                    let exported = try Documents.document(Documents.annotatedPDF(file, drawing: drawing))
                    let page = try XCTUnwrap(exported.page(at: 0))
                    let paths = page.annotations.filter { $0.type == "Ink" }
                    XCTAssertEqual(paths.count, 1)
                    let border = try XCTUnwrap(paths.first?.border).lineWidth
                    page.displaysAnnotations = true
                    let copy = renderer.image { context in
                        let g = context.cgContext
                        g.setFillColor(UIColor.white.cgColor)
                        g.fill(box)
                        g.translateBy(x: 0, y: box.height)
                        g.scaleBy(x: 1, y: -1)
                        page.draw(with: .mediaBox, to: g)
                    }
                    let expected = try inkPixelCount(native, in: slice)
                    let actual = try inkPixelCount(copy, in: slice)
                    let kind = ink.inkType == .pen ? "pen" : "monoline"
                    let detail = "ink=\(kind) point=\(width) scale=\(scale)" +
                        " bounds=\(stroke.renderBounds.height) border=\(border)" +
                        " pxPerPoint=\(format.scale) nativePx=\(expected) pdfPx=\(actual)"
                    print("native-pdf-width-v1 \(detail)")
                    XCTAssertGreaterThan(expected, 0, detail)
                    XCTAssertGreaterThan(actual, 0, detail)
                    XCTAssertEqual(border, CGFloat(expected) / format.scale, accuracy: 0.5, detail)
                    XCTAssertLessThanOrEqual(abs(actual - expected), 4, detail)
                }
            }
        }
    }

    @MainActor
    func testPartialErasureAndLineWeightSurviveAttachmentAndNotebookPDF() async throws {
        let local = CGRect(x: 0, y: 0, width: 240, height: 180)
        let frame = local.offsetBy(dx: 128, dy: 160)
        let original = UIGraphicsPDFRenderer(bounds: local).pdfData { context in
            context.beginPage()
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(local)
        }
        let file = BoardBlock(kind: .pdf, frame: frame, data: original, pdfSizes: [local.size])
        // Two equal-width strokes. Only the first has been partially erased.
        // The mask keeps [0, 94] and [146, 240] in attachment coordinates.
        let mask = UIBezierPath(rect: CGRect(x: frame.minX, y: frame.minY, width: 94, height: frame.height))
        mask.append(UIBezierPath(rect: CGRect(x: frame.minX + 146, y: frame.minY, width: 94, height: frame.height)))
        func line(_ y: CGFloat, mask: UIBezierPath? = nil) -> PKStroke {
            let samples = (0...18).map { i -> PKStrokePoint in
                let point = CGPoint(x: frame.minX + 30 + CGFloat(i) * 10, y: frame.minY + y)
                return PKStrokePoint(location: point, timeOffset: Double(i) / 60, size: CGSize(width: 16, height: 16),
                                     opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            let path = PKStrokePath(controlPoints: samples, creationDate: Date(timeIntervalSince1970: Double(y)))
            return PKStroke(ink: PKInk(.pen, color: .blue), path: path, mask: mask)
        }
        let drawing = PKDrawing(strokes: [line(54, mask: mask), line(126)])
        let attachmentBytes = try Documents.annotatedPDF(file, drawing: drawing)
        let attachment = try Documents.document(attachmentBytes)
        let page = try XCTUnwrap(attachment.page(at: 0))
        let paths = page.annotations.filter { $0.type == "Ink" }
        XCTAssertEqual(paths.count, 1)
        XCTAssertEqual(try XCTUnwrap(paths.first?.border).lineWidth, 16, accuracy: 0.5)
        XCTAssertEqual(page.annotations.filter { $0.type == "Stamp" && $0.hasAppearanceStream }.count, 1)

        let pages = NotePages()
        let board = Board(drawing: drawing, blocks: [file], paper: .plain, pages: pages)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await NoteRenderer(board, pages: pages).writePDFPages(to: url, check: {}, completed: { _ in })
        let bookBytes = try Data(contentsOf: url)
        let book = try Documents.document(bookBytes)
        let sheet = try XCTUnwrap(book.page(at: 0))

        // Compare the same 240 × 180 region at two pixels per paper point.
        // Quartz alone draws the page content without PDFKit's annotation overlay.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: local.size, format: format)
        func render(_ page: PDFPage, notebook: Bool, annotations: Bool) throws -> UIImage {
            let ref = try XCTUnwrap(page.pageRef)
            let box = page.bounds(for: .mediaBox)
            let scale = notebook ? NotePages.size.width / box.width : 1
            page.displaysAnnotations = annotations
            return renderer.image { context in
                let g = context.cgContext
                g.setFillColor(UIColor.white.cgColor)
                g.fill(local)
                if notebook { g.translateBy(x: -frame.minX, y: -frame.minY) }
                g.scaleBy(x: scale, y: scale)
                g.translateBy(x: 0, y: box.height)
                g.scaleBy(x: 1, y: -1)
                if annotations { page.draw(with: .mediaBox, to: g) }
                else { g.drawPDFPage(ref) }
            }
        }
        let reference = renderer.image { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(local)
            drawing.image(from: frame, scale: 2).draw(in: local)
        }
        let plain = try render(page, notebook: false, annotations: false)
        XCTAssertEqual(try inkPixelCount(plain, in: local), 0, "The attachment keeps annotations separate")
        let annotated = try render(page, notebook: false, annotations: true)
        let flattened = try render(sheet, notebook: true, annotations: false)

        #if targetEnvironment(simulator)
        let target = "simulator"
        #else
        let target = "device"
        #endif
        #if DEBUG
        let build = "Debug"
        #else
        let build = "Release"
        #endif
        var rows = ["\(target) \(build) iOS-\(UIDevice.current.systemVersion) n=1 pxPerPoint=2",
                    "sourceBytes=\(original.count) attachmentBytes=\(attachmentBytes.count) notebookBytes=\(bookBytes.count)"]
        var native: (gap: Int, masked: Int, solid: Int)?
        for (label, image) in [("PencilKit", reference), ("attachment", annotated), ("notebook", flattened)] {
            let evidence = XCTAttachment(image: image)
            evidence.name = label
            add(evidence)
            // Check both surviving fragments and the entire interior of the gap.
            for x in [CGFloat(60), 150] {
                let side = CGRect(x: x, y: 52, width: 30, height: 4)
                XCTAssertGreaterThan(try inkPixelCount(image, in: side), 450, label)
            }
            let gap = CGRect(x: 98, y: 50, width: 44, height: 8)
            XCTAssertEqual(try inkPixelCount(image, in: gap), 0, "\(label) restored erased ink")
            let row = CGRect(x: 60, y: 54, width: 120, height: 0.5)
            let gapPixels = 240 - (try inkPixelCount(image, in: row))
            let masked = try inkPixelCount(image, in: CGRect(x: 72, y: 38, width: 0.5, height: 32))
            let solid = try inkPixelCount(image, in: CGRect(x: 72, y: 110, width: 0.5, height: 32))
            rows.append("\(label) gapPx=\(gapPixels) maskedWidthPx=\(masked) solidWidthPx=\(solid)")
            // Check the native fixture against its geometry first. Compare each
            // export to the measured native profile, allowing for resampling.
            let expected = native ?? (gap: 104, masked: 32, solid: 32)
            XCTAssertLessThanOrEqual(abs(gapPixels - expected.gap), 4, label)
            XCTAssertLessThanOrEqual(abs(masked - expected.masked), 4, label)
            XCTAssertLessThanOrEqual(abs(solid - expected.solid), 4, label)
            if native == nil { native = (gapPixels, masked, solid) }
        }
        for row in rows { print("native-pdf-ink-v1 \(row)") }
        let measurements = XCTAttachment(string: rows.joined(separator: "\n"))
        measurements.name = "native-pdf-ink-v1.txt"
        measurements.lifetime = .keepAlways
        add(measurements)
    }

    @MainActor
    private func inkPixelCount(_ image: UIImage, in rect: CGRect) throws -> Int {
        let pixels = rect.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
        let crop = try XCTUnwrap(image.cgImage?.cropping(to: pixels))
        var gray = [UInt8](repeating: 0, count: crop.width * crop.height)
        try gray.withUnsafeMutableBytes { bytes in
            let g = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: crop.width, height: crop.height,
                                            bitsPerComponent: 8, bytesPerRow: crop.width,
                                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            g.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return gray.filter { $0 < 180 }.count
    }
}

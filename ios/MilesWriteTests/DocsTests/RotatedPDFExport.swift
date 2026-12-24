import PDFKit
import PencilKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    // Use the PDF coordinate definitions as an independent oracle. Quartz's
    // drawing transform already incorporates /Rotate. Do not call the export
    // transform or apply the page rotation as an additional rotation here.
    private func userPoint(_ point: CGPoint, crop: CGRect, rotation: Int) -> CGPoint {
        switch rotation {
        case 0:   return CGPoint(x: crop.minX + point.x, y: crop.maxY - point.y)
        case 90:  return CGPoint(x: crop.minX + point.y, y: crop.minY + point.x)
        case 180: return CGPoint(x: crop.maxX - point.x, y: crop.minY + point.y)
        case 270: return CGPoint(x: crop.maxX - point.y, y: crop.maxY - point.x)
        default: preconditionFailure("Unexpected test rotation")
        }
    }

    @MainActor
    private func verifyHandout(_ page: PDFPage, size: CGSize, pen: CGPoint, stamp: CGPoint, scale: CGFloat,
                               context label: String) throws {
        // Rasterize the exported page independently of the app's preview.
        // Probe the interior of each mark, away from antialiased edges.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        page.displaysAnnotations = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let g = renderer.cgContext
            g.setFillColor(UIColor.white.cgColor)
            g.fill(CGRect(origin: .zero, size: size))
            g.translateBy(x: 0, y: size.height)
            g.scaleBy(x: 1, y: -1)
            page.draw(with: .cropBox, to: g)
        }
        let raster = try XCTUnwrap(image.cgImage, label)
        var attached = false
        func check(_ point: CGPoint, channel: Int, mark: String) throws {
            let rect = CGRect(x: floor(point.x) - 2, y: floor(point.y) - 2, width: 5, height: 5)
            let patch = try XCTUnwrap(raster.cropping(to: rect), "\(label) \(mark)")
            var rgba = [UInt8](repeating: 0, count: 100)
            try rgba.withUnsafeMutableBytes { pixels in
                let g = try XCTUnwrap(CGContext(data: pixels.baseAddress, width: 5, height: 5, bitsPerComponent: 8,
                                                bytesPerRow: 20, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                    CGBitmapInfo.byteOrder32Big.rawValue))
                g.draw(patch, in: CGRect(x: 0, y: 0, width: 5, height: 5))
            }
            let matches = stride(from: 0, to: rgba.count, by: 4).filter { i in
                let primary = Int(rgba[i + channel])
                let other = max(rgba[i + (channel + 1) % 3], rgba[i + (channel + 2) % 3])
                return primary > 130 && primary - Int(other) > 80
            }
            if matches.count <= 12 && !attached {
                let evidence = XCTAttachment(image: image)
                evidence.name = label
                add(evidence)
                attached = true
            }
            XCTAssertGreaterThan(matches.count, 12, "\(label) \(mark) at \(point)")
        }
        try check(pen, channel: 0, mark: "red pen")
        try check(stamp, channel: 1, mark: "green variable-width stroke")
        try check(CGPoint(x: pen.x, y: pen.y + 18 * scale), channel: 2, mark: "original blue target")
    }

    @MainActor
    func testRotatedCropKeepsBothInkLayersOnTargetInAttachmentAndWholeBook() async throws {
        let media = CGRect(x: 0, y: 0, width: 320, height: 420)
        let crop = CGRect(x: 20, y: 34, width: 260, height: 360)
        let pen = CGPoint(x: 62, y: 72), stamp = CGPoint(x: 173, y: 184)
        let offset = CGPoint(x: 108, y: 152)
        func world(_ point: CGPoint) -> CGPoint { CGPoint(x: offset.x + point.x, y: offset.y + point.y) }
        func stroke(_ center: CGPoint, variable: Bool) -> PKStroke {
            let points = (0...8).map { index in
                let width = CGFloat(variable ? 14 - abs(index - 4) * 2 : 10)
                return PKStrokePoint(location: CGPoint(x: center.x + CGFloat(index - 4) * 5, y: center.y),
                                     timeOffset: Double(index) / 60, size: CGSize(width: width, height: width),
                                     opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: variable ? .green : .red),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 42)))
        }

        for rotation in [0, 90, 180, 270] {
            let label = "Rotate \(rotation)"
            let display = rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
            let target = userPoint(pen, crop: crop, rotation: rotation)
            let original = UIGraphicsPDFRenderer(bounds: media).pdfData { renderer in
                renderer.beginPage()
                renderer.cgContext.setFillColor(UIColor.blue.cgColor)
                renderer.cgContext.fillEllipse(in: CGRect(x: target.x - 26, y: media.height - target.y - 26,
                                                          width: 52, height: 52))
                ("Handout" as NSString).draw(at: CGPoint(x: 114, y: 135),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.black])
            }
            let source = try XCTUnwrap(PDFDocument(data: original))
            let sheet = try XCTUnwrap(source.page(at: 0))
            sheet.setBounds(crop, for: .cropBox)
            sheet.rotation = rotation
            let bytes = try XCTUnwrap(source.dataRepresentation())
            let reopened = try Documents.document(bytes)
            let actual = try XCTUnwrap(reopened.page(at: 0)?.pageRef)
            XCTAssertEqual((Int(actual.rotationAngle) + 360) % 360, rotation, label)
            XCTAssertEqual(actual.getBoxRect(.cropBox), crop, label)
            XCTAssertEqual(try Documents.pageSizes(reopened), [display], label)

            var item = BoardBlock(kind: .pdf, frame: CGRect(origin: offset, size: display),
                                  data: bytes, pdfSizes: [display])
            XCTAssertEqual(try Documents.annotatedPDF(item, drawing: PKDrawing()), bytes, label)
            // Red starts in the live canvas. Green is a stored page-local stroke.
            let live = PKDrawing(strokes: [stroke(world(pen), variable: false)])
            item.pageInk = [0: PKDrawing(strokes: [stroke(stamp, variable: true)]).dataRepresentation()]
            let attachment = try Documents.document(Documents.annotatedPDF(item, drawing: live))
            let annotated = try XCTUnwrap(attachment.page(at: 0))
            XCTAssertEqual(attachment.pageCount, 1)
            XCTAssertTrue(annotated.string?.contains("Handout") == true, label)
            XCTAssertEqual((annotated.rotation + 360) % 360, rotation, label)
            for (kind, point) in [("Ink", pen), ("Stamp", stamp)] {
                let matches = annotated.annotations.filter { $0.type == kind }
                XCTAssertEqual(matches.count, 1, label)
                let mark = try XCTUnwrap(matches.first)
                let expected = userPoint(point, crop: crop, rotation: rotation)
                XCTAssertEqual(mark.bounds.midX, expected.x, accuracy: 2, "\(label) \(kind)")
                XCTAssertEqual(mark.bounds.midY, expected.y, accuracy: 2, "\(label) \(kind)")
                if kind == "Stamp" { XCTAssertTrue(mark.hasAppearanceStream, label) }
            }
            try verifyHandout(annotated, size: display, pen: pen, stamp: stamp, scale: 1, context: "\(label) attachment")
            XCTAssertEqual(item.data, bytes, label)

            let pages = NotePages()
            let scene = Board(drawing: live, blocks: [item], paper: .plain, pages: pages)
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            try await NoteRenderer(scene, pages: pages).writePDFPages(to: url, check: {}, completed: { _ in })
            let exported = try XCTUnwrap(PDFDocument(url: url))
            XCTAssertEqual(exported.pageCount, 1)
            let output = try XCTUnwrap(exported.page(at: 0))
            XCTAssertTrue(output.string?.contains("Handout") == true, label)
            let size = output.bounds(for: .mediaBox).size
            let scale = size.width / NotePages.size.width
            let toPDF = CGAffineTransform(scaleX: scale, y: scale)
            try verifyHandout(output, size: size, pen: world(pen).applying(toPDF), stamp: world(stamp).applying(toPDF),
                              scale: scale, context: "\(label) notebook")
        }
    }
}

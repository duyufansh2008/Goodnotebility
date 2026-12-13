import PencilKit
import UIKit

enum Notability {
    static func board(_ data: Data, name: String) throws -> Board {
        guard !data.isEmpty, data.count <= Documents.maxBytes else { throw DocumentError.large }
        var pdf: Data?, objects: [Any] = []
        if name.lowercased().hasSuffix(".pdf") {
            pdf = data
        } else {
            let zip = try DocumentPackage(data)
            let sessions = zip.paths.filter { $0.split(separator: "/").last?.lowercased() == "session.plist" }
            let documents = zip.paths.filter { $0.lowercased().hasSuffix(".pdf") }
            guard sessions.count == 1, let session = sessions.first, documents.count <= 1 else { throw DocumentError.invalid }
            let bytes = try zip.read(session, limit: 48 * 1024 * 1024)
            // Read the object table as plain data. Never unarchive classes from Drive.
            guard let archive = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
                  let rows = archive["$objects"] as? [Any] else { throw DocumentError.invalid }
            objects = rows
            if let path = documents.first { pdf = try zip.read(path, limit: Documents.maxBytes) }
        }
        var board = Board()
        let origin = CGPoint(x: Board.size.width / 2, y: Board.size.height / 2)
        var scale: CGFloat = 1, height: CGFloat = 1, lastPage = 0, width: CGFloat = 574
        for case let row as [String: Any] in objects {
            if let number = row["pageWidthInDocumentCoordsKey"] as? NSNumber, (100...32768).contains(number.doubleValue) {
                width = CGFloat(number.doubleValue)
            }
        }
        if let pdf {
            var block = BoardBlock(kind: .pdf, title: String(name.prefix(255)), data: pdf)
            let sizes = try Documents.pageSizes(Documents.document(pdf))
            guard let first = sizes.first else { throw DocumentError.pdf }
            block.pdfSizes = sizes
            block.frame.origin = origin
            block.updatePDFFrame()
            guard block.valid else { throw DocumentError.pdf }
            board.blocks = [block]
            scale = first.width / width
            width = first.width
            height = first.height
            lastPage = sizes.count - 1
        }
        var strokes = [PKStroke](), total = 0
        for case let row as [String: Any] in objects where row["curvespoints"] != nil {
            guard let points = row["curvespoints"] as? Data, let sizes = row["curvesnumpoints"] as? Data,
                  let pens = row["curveswidth"] as? Data, let colors = row["curvescolors"] as? Data,
                  points.count % 8 == 0, sizes.count % 4 == 0, pens.count == sizes.count, colors.count == sizes.count
            else { throw DocumentError.invalid }
            total += points.count / 8
            guard total <= 1_500_000, strokes.count + sizes.count / 4 <= 100_000 else { throw DocumentError.large }
            func number(_ bytes: Data, _ i: Int) -> UInt32 {
                bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            }
            var offset = 0
            for i in stride(from: 0, to: sizes.count, by: 4) {
                try Task.checkCancellation()
                let n = Int(number(sizes, i)), pen = CGFloat(Float(bitPattern: number(pens, i)))
                guard n > 0, offset + n * 8 <= points.count, pen.isFinite, pen > 0 else { throw DocumentError.invalid }
                let size = min(48, max(0.6, pen)) * scale
                let light = colors[i] > 235 && colors[i+1] > 235 && colors[i+2] > 235
                let color = light ? UIColor(inkHex: "#20242a") : UIColor(red: CGFloat(colors[i]) / 255,
                    green: CGFloat(colors[i+1]) / 255, blue: CGFloat(colors[i+2]) / 255, alpha: 1)
                let ink = PKInk(colors[i+3] < 200 ? .marker : .pen, color: color)
                var path = [PKStrokePoint]()
                path.reserveCapacity(n)
                for j in 0..<n {
                    let x = CGFloat(Float(bitPattern: number(points, offset))) * scale
                    let y = CGFloat(Float(bitPattern: number(points, offset+4))) * scale
                    guard abs(x) < 1e7, abs(y) < 1e7, height > 0 else { throw DocumentError.invalid }
                    let page = min(CGFloat(lastPage), max(0, floor(y / height)))
                    let location = CGPoint(x: origin.x + x, y: origin.y + y + page * 16)
                    path.append(PKStrokePoint(location: location, timeOffset: Double(j) * 0.008,
                        size: CGSize(width: size, height: size), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2))
                    offset += 8
                }
                strokes.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: path, creationDate: Date())))
            }
            guard offset == points.count else { throw DocumentError.invalid }
        }
        guard !strokes.isEmpty || pdf != nil else { throw DocumentError.unsupported }
        board.drawing = PKDrawing(strokes: strokes)
        board.center = CGPoint(x: origin.x + width/2, y: origin.y + 300)
        board.zoom = 0.55
        return board
    }
}

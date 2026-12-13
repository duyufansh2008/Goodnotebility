import Foundation
import PencilKit

/// The native preview keeps its own document. Never reinterpret a web backup as PencilKit data.
struct Board {
    static let size = CGSize(width: 8192, height: 8192)
    static let magnification: ClosedRange<CGFloat> = 0.25...8

    var drawing = PKDrawing()
    var zoom: CGFloat = 1
    var center = CGPoint(x: size.width / 2, y: size.height / 2)

    func offset(in viewport: CGSize) -> CGPoint {
        func axis(_ point: CGFloat, _ available: CGFloat, _ extent: CGFloat) -> CGFloat {
            min(max(0, extent * zoom - available), max(0, point * zoom - available / 2))
        }
        return CGPoint(x: axis(center.x, viewport.width, Self.size.width),
                       y: axis(center.y, viewport.height, Self.size.height))
    }
}

struct BoardStore {
    let url: URL

    private struct File: Codable {
        let version: Int
        let strokes: Data
        let zoom: CGFloat
        let center: CGPoint
    }

    func load() throws -> Board {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return Board()
        }
        let file = try PropertyListDecoder().decode(File.self, from: data)
        guard file.version == 1, Board.magnification.contains(file.zoom),
              file.center.x.isFinite, file.center.y.isFinite else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Board(drawing: try PKDrawing(data: file.strokes), zoom: file.zoom, center: file.center)
    }

    func save(_ board: Board) throws {
        let file = File(version: 1, strokes: board.drawing.dataRepresentation(),
                        zoom: board.zoom, center: board.center)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

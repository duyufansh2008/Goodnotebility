import Foundation

enum BlockKind: String, Codable {
    case text, sheet, image, pdf, word, presentation, epub, video
}

/// Original browser thumbnails are often the only copy of a rendered office page.
struct DocumentPreviewPage: Codable, Equatable {
    var width: CGFloat
    var height: CGFloat
    var image: Data
    var png: Bool
}

struct BoardBlock: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var kind: BlockKind
    var title: String = ""
    var frame: CGRect = CGRect(x: 0, y: 0, width: 380, height: 180)
    var rotation: CGFloat = 0
    var text: String = ""
    var rows: [[String]] = []
    var color: String = "#151716"
    var size: CGFloat = 22
    var data: Data? = nil
    var page: Int = 0
    var mode: String = "single"
    var notes: [Int: String] = [:]
    var pageInk: [Int: Data]?
    // Only PDF has a web book anchor. Keep native document markup separate
    // so older PDF import/export code never mistakes office pages for PDFs.
    var documentInk: [Int: Data]?
    var webPages: [DocumentPreviewPage]?
    var webTextDocument: Bool?
    var videoType: String?
    var numberCells: [Int: Double]? = nil
    var thumbnail: Data? = nil
    // XLSX formulas use the same stable 12-column address space as numberCells.
    // rows always contains the last displayed value for older readers.
    var formulaCells: [Int: String]? = nil
    var chapterNames: [Int: String]? = nil
    var bookmarks: Set<Int>? = nil
}

extension BoardBlock {
    var needsNativeArchive: Bool {
        documentInk?.isEmpty == false || formulaCells?.isEmpty == false || bookmarks?.isEmpty == false
    }

    var supportsMarkup: Bool {
        switch kind {
        case .pdf, .word, .presentation, .epub: return true
        default: return false
        }
    }

    var markupInk: [Int: Data]? {
        get { kind == .pdf ? pageInk : documentInk }
        set {
            if kind == .pdf { pageInk = newValue }
            else if supportsMarkup { documentInk = newValue }
        }
    }

    var valid: Bool {
        id.range(of: "^[a-zA-Z0-9_-]{1,96}$", options: .regularExpression) != nil &&
        abs(frame.midX) <= 1e8 && abs(frame.midY) <= 1e8 &&
        (0.01...32768).contains(frame.width) && (0.01...32768).contains(frame.height) &&
        rotation.isFinite && (1...512).contains(size) && page >= 0 && page < 100000 &&
        rows.count <= 10000 && rows.allSatisfy { $0.count <= 256 } &&
        (formulaCells?.allSatisfy { (0..<720).contains($0.key) && $0.value.utf16.count <= 240 } ?? true) &&
        (webPages?.count ?? 0) <= 120 && (numberCells?.count ?? 0) <= 720 &&
        (webPages?.allSatisfy { (0.01...32768).contains($0.width) && (0.01...32768).contains($0.height) &&
            !$0.image.isEmpty && $0.image.count <= 54 * 1024 * 1024 } ?? true) &&
        (data?.count ?? 0) <= 128 * 1024 * 1024
    }
    mutating func center(at point: CGPoint) {
        frame.origin = CGPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2)
    }
}

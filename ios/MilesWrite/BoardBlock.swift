import Foundation

enum BlockKind: String, Codable {
    case text, sheet, image, pdf, word, presentation, epub, video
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
    var pageInk: [Int: Data]? = nil
    var thumbnail: Data? = nil
}

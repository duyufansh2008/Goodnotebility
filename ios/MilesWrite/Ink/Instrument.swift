enum Instrument: String, CaseIterable {
    case pen = "铅笔", eraser = "橡皮", marker = "荧光笔", text = "文字", move = "选择", lasso = "套索"

    var web: String {
        switch self {
        case .pen: return "pencil"
        case .marker: return "marker"
        case .eraser: return "eraser"
        case .text: return "text"
        case .lasso: return "lasso"
        case .move: return "select"
        }
    }
    init?(web: String) {
        guard let known = Self.allCases.first(where: { $0.web == web }) else { return nil }
        self = known
    }
}

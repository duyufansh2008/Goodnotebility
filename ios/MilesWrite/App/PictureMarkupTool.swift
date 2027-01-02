import SwiftUI
import PaperKit
import PencilKit

/// The four persistent commands in the app's image-markup toolbar. Read the
/// observable controller properties directly, instead of maintaining a
/// second selected-tool state that would drift after an insertion or undo.
@available(iOS 26, *)
enum PictureMarkupTool: CaseIterable, Hashable {
    case selection, pen, marker, eraser

    var title: LocalizedStringKey {
        switch self {
        case .selection: "选择"
        case .pen: "笔"
        case .marker: "荧光笔"
        case .eraser: "橡皮"
        }
    }

    var symbol: String {
        switch self {
        case .selection: "cursorarrow"
        case .pen: "pencil"
        case .marker: "highlighter"
        case .eraser: "eraser"
        }
    }

    @MainActor
    static func current(in editor: PaperMarkupViewController) -> Self? {
        if editor.directTouchMode == .selection { return .selection }
        guard editor.directTouchMode == .drawing else { return nil }
        if editor.drawingTool is PKEraserTool { return .eraser }
        if let ink = editor.drawingTool as? PKInkingTool {
            switch ink.inkType {
            case .pen: return .pen
            case .marker: return .marker
            default: break
            }
        }
        // Don't guess a familiar button when a different system ink is active.
        return nil
    }

    @MainActor
    func apply(to editor: PaperMarkupViewController) {
        switch self {
        case .selection:
            editor.directTouchMode = .selection
        case .pen:
            editor.directTouchMode = .drawing
            editor.drawingTool = PKInkingTool(.pen, color: .systemRed, width: 4)
        case .marker:
            editor.directTouchMode = .drawing
            editor.drawingTool = PKInkingTool(.marker, color: .systemYellow, width: 22)
        case .eraser:
            editor.directTouchMode = .drawing
            editor.drawingTool = PKEraserTool(.bitmap)
        }
    }
}

import SwiftUI
import PencilKit

enum InlineSheetCommit: Equatable {
    case close, keepDraft, update

    static func initialDraft(_ source: BoardBlock) -> BoardBlock {
        // BlockEditor gives an empty legacy table a starter grid on appearance.
        var draft = source
        if draft.rows.isEmpty { draft.rows = Array(repeating: ["", "", ""], count: 4) }
        return draft
    }

    static func decision(original: BoardBlock, draft: BoardBlock, current: BoardBlock?,
                         admittedOwner: UInt64?, currentOwner: UInt64?) -> Self {
        if draft == initialDraft(original) { return .close }
        guard let admittedOwner, currentOwner == admittedOwner, current == original,
              original.kind == .sheet, draft.kind == .sheet, draft.id == original.id, draft.valid
        else { return .keepDraft }
        return .update
    }
}

struct InlineSheet: View {
    // Keep the first source value and desk lease across state-driven re-renders.
    @State private var original: BoardBlock
    @State private var admittedOwner: UInt64?
    @State private var block: BoardBlock
    @State private var saveConflict = false
    let owner: UInt64?
    let viewport: CGRect
    let zoom: CGFloat
    let close: (String) -> Void
    let commit: (BoardBlock, BoardBlock, UInt64?) -> InlineSheetCommit

    init(block: BoardBlock, owner: UInt64?, viewport: CGRect, zoom: CGFloat,
         close: @escaping (String) -> Void,
         commit: @escaping (BoardBlock, BoardBlock, UInt64?) -> InlineSheetCommit) {
        _original = State(initialValue: block)
        _admittedOwner = State(initialValue: owner)
        _block = State(initialValue: InlineSheetCommit.initialDraft(block))
        self.owner = owner
        self.viewport = viewport
        self.zoom = zoom
        self.close = close
        self.commit = commit
    }

    var body: some View {
        Group {
            if let admittedOwner, owner == admittedOwner {
                editor
            }
        }
        .onChange(of: owner) { _, owner in
            // A lock can transiently hide this same desk. A different admission
            // must not display or publish the earlier desk's private draft.
            if let owner, owner != admittedOwner { close(original.id) }
        }
    }

    private var editor: some View {
        GeometryReader { area in
            let w = max(1, min(area.size.width - 24, max(320, block.frame.width * zoom)))
            let h = max(1, min(area.size.height - 40, max(240, block.frame.height * zoom)))
            VStack(spacing: 0) {
                HStack {
                    Button("取消") { close(original.id) }.keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("inline-sheet-cancel")
                    Spacer()
                    Text(verbatim: block.title).font(.headline).lineLimit(1)
                    Spacer()
                    let done = Button("完成") {
                        switch commit(original, block, admittedOwner) {
                        case .close, .update: close(original.id)
                        case .keepDraft: saveConflict = true
                        }
                    }.disabled(!block.valid).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("inline-sheet-done")
                    #if DEBUG && targetEnvironment(simulator)
                    done.accessibilityValue(Text(verbatim: original.id))
                    #else
                    done
                    #endif
                }.padding()
                if saveConflict {
                    Text("表格没有保存。可以先复制当前编辑的内容。", tableName: "Canvas")
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                        .accessibilityIdentifier("inline-sheet-conflict")
                }
                BlockEditor(block: $block)
            }.frame(width: w, height: h)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.13), radius: 12)
                .position(x: max(w/2, min(area.size.width - w/2, (block.frame.midX - viewport.minX) * zoom)),
                          y: max(h/2, min(area.size.height - h/2, (block.frame.midY - viewport.minY) * zoom)))
        }
    }
}

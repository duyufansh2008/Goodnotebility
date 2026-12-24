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
    let work: CGRect
    let close: (String) -> Void
    let commit: (BoardBlock, BoardBlock, UInt64?) -> InlineSheetCommit

    init(block: BoardBlock, owner: UInt64?, viewport: CGRect, zoom: CGFloat, work: CGRect,
         close: @escaping (String) -> Void,
         commit: @escaping (BoardBlock, BoardBlock, UInt64?) -> InlineSheetCommit) {
        _original = State(initialValue: block)
        _admittedOwner = State(initialValue: owner)
        _block = State(initialValue: InlineSheetCommit.initialDraft(block))
        self.owner = owner
        self.viewport = viewport
        self.zoom = zoom
        self.work = work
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
        let frame = Self.editorFrame(block: block.frame, viewport: viewport, zoom: zoom, work: work)
        return VStack(spacing: 0) {
            HStack {
                Button { close(original.id) } label: {
                    Text("取消").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("inline-sheet-cancel")
                TextField("标题", text: $block.title)
                    .textFieldStyle(.roundedBorder)
                    .font(.headline)
                    .accessibilityLabel("标题")
                let done = Button {
                    switch commit(original, block, admittedOwner) {
                    case .close, .update: close(original.id)
                    case .keepDraft: saveConflict = true
                    }
                } label: {
                    Text("完成").fontWeight(.semibold)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .disabled(!block.valid).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("inline-sheet-done")
                #if DEBUG && targetEnvironment(simulator)
                done.accessibilityValue(Text(verbatim: original.id))
                #else
                done
                #endif
            }.padding(.horizontal, 12).padding(.vertical, 4)
            if saveConflict {
                Text("表格没有保存。可以先复制当前编辑的内容。", tableName: "Canvas")
                    .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                    .accessibilityIdentifier("inline-sheet-conflict")
            }
            BlockEditor(block: $block, inlineTable: true)
        }
            .frame(width: frame.width, height: frame.height)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.13), radius: 12)
            .position(x: frame.midX, y: frame.midY)
    }

    // The on-paper preview is small. The editable grid needs room for the
    // default four columns, five rows and a formula. Keep the history buttons
    // reachable above it while the desk resizes around the docked keyboard.
    static func editorFrame(block: CGRect, viewport: CGRect, zoom: CGFloat, work: CGRect) -> CGRect {
        let top = min(work.width < 248 ? 108 : 56, max(0, work.height - 160))
        let width = max(1, min(work.width, max(710, block.width * zoom)))
        let height = max(1, min(work.height - top, max(420, block.height * zoom)))
        let x = (block.midX - viewport.minX) * zoom - width / 2
        let y = (block.midY - viewport.minY) * zoom - height / 2
        return CGRect(x: max(work.minX, min(work.maxX - width, x)),
                      y: max(work.minY + top, min(work.maxY - height, y)),
                      width: width, height: height)
    }
}

import PencilKit
import SwiftUI

@main
struct MilesWriteApp: App {
    var body: some Scene {
        WindowGroup { WritingDesk() }
    }
}

private struct Canvas: UIViewControllerRepresentable {
    let controller: CanvasController
    let fingerDrawing: Bool

    func makeUIViewController(context: Context) -> CanvasController { controller }
    func updateUIViewController(_ controller: CanvasController, context: Context) {
        controller.setFingerDrawing(fingerDrawing)
    }
}

private struct WritingDesk: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @StateObject private var board = CanvasController(store: BoardStore(
        url: URL.applicationSupportDirectory.appending(path: "Notebook.mwpk")
    ))
    private let accent = Color(red: 0.12, green: 0.32, blue: 0.79)

    var body: some View {
        Canvas(controller: board, fingerDrawing: fingerDrawing)
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                if board.status != .unreadable {
                    HStack {
                        Button { board.save() } label: {
                            Label(board.status.rawValue, systemImage: statusIcon)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(board.status == .failed ? Color.red : .secondary)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                        }
                        .disabled(board.status == .saved)
                        .deskMaterial()
                        Spacer()
                        Menu {
                            ForEach([25, 50, 100, 150, 200, 400, 800], id: \.self) { value in
                                Button("\(value)%") { board.setZoom(CGFloat(value) / 100) }
                            }
                        } label: {
                            Text("\(board.zoomPercent)%")
                                .monospacedDigit().font(.subheadline.weight(.semibold))
                                .frame(minWidth: 72, minHeight: 44)
                        }
                        .accessibilityLabel("缩放比例")
                        .accessibilityValue("\(board.zoomPercent)%")
                        .deskMaterial()
                    }
                    .padding(12)
                }
            }
            .overlay(alignment: .bottom) {
                if board.status == .unreadable {
                    VStack(spacing: 16) {
                        Text(board.status.rawValue)
                        Button("重新读取") { board.restore() }.buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                } else {
                    VStack(spacing: 10) {
                        if !fingerDrawing && UIDevice.current.userInterfaceIdiom == .phone {
                            Text("点按手指图标即可用手指书写").font(.footnote).foregroundStyle(.secondary)
                        }
                        toolbar
                    }
                    .padding(.bottom, 14)
                }
            }
            .tint(accent)
            .preferredColorScheme(.light)
            .onChange(of: phase) { _, next in
                if next != .active { board.save() }
            }
    }

    private var statusIcon: String {
        switch board.status {
        case .saved: return "checkmark.circle"
        case .pending: return "arrow.down.to.line"
        case .failed, .unreadable: return "exclamationmark.triangle"
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            Button { board.canvas.undoManager?.undo() } label: { icon("arrow.uturn.backward") }
                .accessibilityLabel("撤销").disabled(!board.canUndo)
            Button { board.canvas.undoManager?.redo() } label: { icon("arrow.uturn.forward") }
                .accessibilityLabel("重做").disabled(!board.canRedo)
            Divider().frame(height: 22)
            ForEach(Instrument.allCases, id: \.self) { item in
                let selected = board.instrument == item
                Button { board.instrument = item } label: {
                    icon(item.symbol, selected: selected)
                }
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider().frame(height: 22)
            Button { fingerDrawing.toggle() } label: {
                icon("hand.draw", selected: fingerDrawing)
            }
            .accessibilityLabel("单指书写")
            .accessibilityValue(fingerDrawing ? "已开启" : "已关闭")
        }
        .buttonStyle(.plain)
        .padding(4)
        .deskMaterial()
    }

    private func icon(_ name: String, selected: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(selected ? Color.white : .primary)
            .frame(width: 44, height: 44)
            .background(selected ? accent : Color.clear, in: Circle())
            .contentShape(Rectangle())
    }
}

private extension View {
    @ViewBuilder func deskMaterial() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
        #else
        background(.regularMaterial, in: Capsule())
        #endif
    }
}

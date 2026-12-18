import Combine
import SwiftUI

/// A local dwell timer. No camera, screenshots, content analysis or persistent log.
struct FocusOffer: View {
    @ObservedObject var board: CanvasController
    @Environment(\.scenePhase) private var phase
    @State private var tracked: String?
    @State private var offered: String?
    @State private var declined: String?

    private func candidate() -> BoardBlock? {
        guard board.ready else { return nil }
        let viewport = board.visible
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let center = CGPoint(x: viewport.midX, y: viewport.midY)
        guard let (file, focusFrame) = board.readingHit(center), file.kind != .text, file.data != nil else { return nil }
        let visible = focusFrame.applying(file.worldToPDF.inverted()).intersection(viewport)
        guard visible.width * visible.height >= viewport.width * viewport.height * 0.12 else { return nil }
        return file
    }

    private func track() {
        let next = phase == .active ? candidate()?.id : nil
        guard tracked != next else { return }
        tracked = next
        offered = nil
        declined = nil
    }

    var body: some View {
        ZStack {
            if let offered {
                HStack(spacing: 8) {
                    Button {
                        guard let file = candidate(), file.id == offered else { return }
                        board.enterFocus(file)
                    } label: { Label("专注", systemImage: "viewfinder").padding(.horizontal, 12).frame(height: 44) }
                    .accessibilityIdentifier("focus-enter")
                    Button { declined = offered; self.offered = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("暂不专注")
                }.deskMaterial().padding(.top, 16)
            }
        }
        .onChange(of: phase, initial: true) { _, _ in track() }
        .onReceive(board.viewportChanges.debounce(for: .milliseconds(120), scheduler: RunLoop.main)) { track() }
        .task(id: tracked) {
            guard let id = tracked, declined != id else { return }
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard phase == .active, tracked == id, declined != id, candidate()?.id == id else { return }
            offered = id
        }
    }
}

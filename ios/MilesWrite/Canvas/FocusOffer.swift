import SwiftUI

/// A local dwell timer. No camera, screenshots, content analysis or persistent log.
struct FocusOffer: View {
    @ObservedObject var board: CanvasController
    @Environment(\.scenePhase) private var phase
    @State private var offered: String?
    @State private var declined: String?

    private func candidate() -> BoardBlock? {
        guard board.ready else { return nil }
        let viewport = board.visible
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let center = CGPoint(x: viewport.midX, y: viewport.midY)
        guard let file = board.hit(center, reading: true), file.kind != .text, file.data != nil else { return nil }
        let visible = file.focusFrame.applying(file.worldToPDF.inverted()).intersection(viewport)
        guard visible.width * visible.height >= viewport.width * viewport.height * 0.12 else { return nil }
        return file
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
        .task(id: phase) {
            offered = nil
            guard phase == .active else { return }
            var tracked: String?
            var since = ContinuousClock.now
            while !Task.isCancelled {
                let id = candidate()?.id
                if id != tracked {
                    tracked = id
                    offered = nil
                    declined = nil
                    since = .now
                } else if let id, declined != id, offered == nil, since.duration(to: .now) >= .seconds(20) {
                    offered = id
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }
}

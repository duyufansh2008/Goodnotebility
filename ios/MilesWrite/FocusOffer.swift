import SwiftUI
import PencilKit

/// A local dwell timer. No camera, screenshots, content analysis or persistent log.
struct FocusOffer: View {
    @ObservedObject var board: CanvasController
    let open: (BoardBlock) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var offered: String?
    @State private var declined: String?

    private func candidate() -> BoardBlock? {
        guard board.ready, !board.canvas.isDragging, !board.canvas.isDecelerating,
              !board.canvas.isZooming else { return nil }
        let viewport = board.visible
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let center = CGPoint(x: viewport.midX, y: viewport.midY)
        guard let file = board.hit(center), file.kind != .text, file.data != nil else { return nil }
        let visible = file.frame.intersection(viewport)
        guard visible.width * visible.height >= viewport.width * viewport.height * 0.12 else { return nil }
        return file
    }

    var body: some View {
        ZStack {
            if let offered {
                HStack(spacing: 8) {
                    Button {
                        guard let file = candidate(), file.id == offered else { return }
                        open(file)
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

/// Observe the same pair of fingers as PDFKit or Quick Look without blocking document zoom.
struct FocusPinch: UIViewRepresentable {
    let ask: () -> Void
    func makeUIView(context: Context) -> Observer { Observer(ask) }
    func updateUIView(_ view: Observer, context: Context) { view.ask = ask }
    static func dismantleUIView(_ view: Observer, coordinator: ()) { view.detach() }

    final class Observer: UIView, UIGestureRecognizerDelegate {
        var ask: () -> Void
        private let pinch = UIPinchGestureRecognizer()
        init(_ ask: @escaping () -> Void) {
            self.ask = ask
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pinch.delegate = self
            pinch.cancelsTouchesInView = false
            pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            pinch.addTarget(self, action: #selector(checkPinch))
        }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(pinch)
        }
        func detach() { pinch.view?.removeGestureRecognizer(pinch) }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let root = window?.rootViewController else { return false }
            var presented = root
            while let next = presented.presentedViewController { presented = next }
            return isDescendant(of: presented.view) && bounds.contains(pinch.location(in: self))
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        @objc private func checkPinch() {
            if pinch.state == .ended, pinch.scale <= 0.52 { ask() }
        }
    }
}

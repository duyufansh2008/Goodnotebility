import SwiftUI

struct TutorPose: Codable, Equatable {
    var position: CGPoint
    var size: CGSize
    var scale: CGFloat

    static func placed(at anchor: CGPoint?, viewport: CGRect, zoom: CGFloat, screen: CGSize) -> Self {
        let width = max(1, min(448, screen.width - 28))
        let height = max(1, min(500, screen.height - 78))
        let origin = anchor.map { CGPoint(x: ($0.x - viewport.minX) * zoom, y: ($0.y - viewport.minY) * zoom) }
            ?? CGPoint(x: screen.width / 2, y: screen.height / 2)
        let left = origin.x + width + 30 <= screen.width ? origin.x + 18 : origin.x - width - 18
        let x = max(12, min(screen.width - width - 12, left))
        let y = max(64, min(screen.height - height - 14, origin.y - height * 0.4))
        return Self(position: CGPoint(x: viewport.minX + x / zoom, y: viewport.minY + y / zoom),
                    size: CGSize(width: width, height: height), scale: 1 / zoom)
    }

    var valid: Bool {
        (0.001...64).contains(scale) && (1...448).contains(size.width) && (1...500).contains(size.height) &&
        abs(position.x) < 1e8 && abs(position.y) < 1e8
    }

    func projected(_ viewport: CGRect, zoom: CGFloat) -> CGRect {
        CGRect(x: (position.x - viewport.minX) * zoom, y: (position.y - viewport.minY) * zoom,
               width: size.width * scale * zoom, height: size.height * scale * zoom)
    }

    func reveal(in screen: CGSize, zoom: CGFloat) -> (CGFloat, CGPoint) {
        let width = size.width * scale, height = size.height * scale
        let z = max(0.125, min(zoom, (screen.width - 28) / width, (screen.height - 78) / height))
        return (z, CGPoint(x: position.x + width / 2, y: position.y + height / 2 - 25 / z))
    }

    func scaled(_ factor: CGFloat, anchor: UnitPoint, zoom: CGFloat) -> Self {
        let next = max(0.42, min(3, scale * zoom * factor)) / zoom
        return Self(position: CGPoint(x: position.x + size.width * (scale - next) * anchor.x,
                                      y: position.y + size.height * (scale - next) * anchor.y),
                    size: size, scale: next)
    }
}

struct TutorFrame<Content: View>: View {
    @ObservedObject var board: CanvasController
    let screen: CGSize
    let anchor: CGPoint?
    let key: String
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pose: TutorPose?
    @GestureState private var moving = CGSize.zero
    @GestureState private var scaling: CGFloat = 1
    @GestureState private var magnification: MagnifyGesture.Value?
    @State private var visible = false
    @State private var line: CGFloat = 0
    @State private var detail: CGFloat = 0

    init(board: CanvasController, screen: CGSize, anchor: CGPoint?, key: String, @ViewBuilder content: () -> Content) {
        self.board = board
        self.screen = screen
        self.anchor = anchor
        self.key = key
        self.content = content()
    }

    private func save(_ value: TutorPose) {
        guard value.valid, let data = try? JSONEncoder().encode(value) else { return }
        pose = value
        UserDefaults.standard.set(data, forKey: key)
    }

    private var zoom: CGFloat { board.canvas.zoomScale }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let pose {
                let factor = magnification?.magnification ?? scaling
                let value = magnification == nil && scaling == 1 ? pose :
                    pose.scaled(factor, anchor: magnification?.startAnchor ?? .topLeading, zoom: zoom)
                let frame = value.projected(board.visible, zoom: zoom)
                card(pose)
                    .frame(width: value.size.width, height: value.size.height)
                    .scaleEffect(value.scale * zoom, anchor: .topLeading)
                    .offset(x: frame.minX + moving.width, y: frame.minY + moving.height)
                let viewport = CGRect(origin: .zero, size: screen).insetBy(dx: 6, dy: 6)
                if !viewport.contains(frame) {
                    Button {
                        let camera = pose.reveal(in: screen, zoom: zoom)
                        board.setZoom(camera.0)
                        board.go(to: camera.1, animated: !reduced)
                    } label: { Label("找回助教", systemImage: "scope").padding(.horizontal, 16).frame(height: 44).deskMaterial() }
                        .position(x: screen.width / 2, y: 36).accessibilityIdentifier("recover-chat")
                }
            }
        }
        .frame(width: screen.width, height: screen.height, alignment: .topLeading)
        .task {
            board.followsViewport = true
            if anchor == nil, let data = UserDefaults.standard.data(forKey: key),
               let old = try? JSONDecoder().decode(TutorPose.self, from: data), old.valid {
                pose = old
            } else { save(.placed(at: anchor, viewport: board.visible, zoom: zoom, screen: screen)) }
            if !reduced && anchor != nil {
                withAnimation(.easeInOut(duration: 0.26)) { line = 1 }
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.15)) { detail = 1 }
                try? await Task.sleep(for: .milliseconds(135))
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { visible = true }
        }
        .onDisappear { board.followsViewport = false }
    }

    private func card(_ pose: TutorPose) -> some View {
        ZStack {
            content.opacity(visible ? 1 : 0).allowsHitTesting(visible)
            if !visible {
                RoundedRectangle(cornerRadius: 26).trim(from: 0, to: line)
                    .stroke(.secondary, lineWidth: 1.4)
                VStack {
                    Divider().padding(.top, 56)
                    Spacer()
                    Divider().padding(.bottom, 58)
                }.padding(.horizontal, 18).scaleEffect(x: detail, y: 1, anchor: .leading)
            }
        }
        .overlay(alignment: .top) {
            Capsule().fill(.secondary.opacity(0.55)).frame(width: 36, height: 4)
                .frame(width: 88, height: 24).contentShape(Rectangle())
                .accessibilityLabel("移动助教")
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($moving) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        var next = pose
                        next.position.x += value.translation.width / zoom
                        next.position.y += value.translation.height / zoom
                        save(next)
                    })
        }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption2)
                .foregroundStyle(.secondary).frame(width: 26, height: 26).contentShape(Rectangle())
                .accessibilityLabel("缩放助教")
                .accessibilityAdjustableAction { direction in
                    save(pose.scaled(direction == .increment ? 1.12 : 1 / 1.12, anchor: .center, zoom: zoom))
                }
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($scaling) { v, state, _ in state = ratio(v.translation, pose) }
                    .onEnded { v in save(pose.scaled(ratio(v.translation, pose), anchor: .topLeading, zoom: zoom)) })
        }
        .simultaneousGesture(MagnifyGesture().updating($magnification) { v, state, _ in state = v }
            .onEnded { v in save(pose.scaled(v.magnification, anchor: v.startAnchor, zoom: zoom)) })
    }

    private func ratio(_ translation: CGSize, _ pose: TutorPose) -> CGFloat {
        let w = pose.size.width, h = pose.size.height
        return 1 + (translation.width * w + translation.height * h) / ((w*w + h*h) * pose.scale * zoom)
    }
}

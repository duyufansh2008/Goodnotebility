import UIKit

/// One link per move. No accumulating sleeps, queued frames or display link while idle.
@MainActor final class LivePan: NSObject {
    private weak var board: CanvasController?
    private var link: CADisplayLink?
    private var continuation: CheckedContinuation<Void,Error>?
    private weak var clock: TutorWritingPlayback?
    private var start: CFTimeInterval?
    private let from, to: CGPoint
    private let z, scale: CGFloat
    private let duration: Double

    private init(_ canvas: CanvasController, end: CGPoint, zoom: CGFloat, distance: CGFloat) {
        board = canvas
        from = canvas.boardCenter
        to = end
        z = canvas.canvas.zoomScale
        scale = zoom
        duration = min(0.72, 0.22 + Double(distance)/3900)
    }

    static func move(_ board: CanvasController, to: CGPoint, scale: CGFloat, instant: Bool = false,
                     distance: CGFloat? = nil, clock: TutorWritingPlayback? = nil) async throws {
        try Task.checkCancellation()
        let origin = board.boardCenter
        let travel = distance ?? hypot(to.x-origin.x,to.y-origin.y)*board.canvas.zoomScale
        let motion = LivePan(board,end:to,zoom:scale,distance:travel)
        motion.clock = clock
        guard !instant, !UIAccessibility.isReduceMotionEnabled, travel > 1 else {
            try motion.apply(1)
            return
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void,Error>) in
                motion.continuation = resume
                let link = CADisplayLink(target:motion,selector:#selector(frame(_:)))
                let hz = Float(board.view.window?.screen.maximumFramesPerSecond ?? 60)
                let peak = ProcessInfo.processInfo.isLowPowerModeEnabled ? min(60,hz) : min(120,hz)
                link.preferredFrameRateRange = CAFrameRateRange(minimum:min(48,peak),maximum:peak,preferred:peak)
                motion.link = link
                link.add(to:.main,forMode:.common)
            }
        } onCancel: {
            Task { @MainActor in motion.finish(.failure(CancellationError())) }
        }
        try Task.checkCancellation()
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = clock?.time ?? link.targetTimestamp
        if start == nil { start = now }
        let t = min(1,max(0,(now - (start ?? now))/duration))
        do {
            try apply(CGFloat(t*t*(3-2*t)))
            if t >= 1 { finish(.success(())) }
        } catch { finish(.failure(error)) }
    }

    private func apply(_ f: CGFloat) throws {
        guard let board, board.acceptsTutorWriting, !board.canvas.isZooming, board.view.window != nil else { throw CancellationError() }
        let center = CGPoint(x:from.x+(to.x-from.x)*f,y:from.y+(to.y-from.y)*f)
        if abs(z-scale) < 0.001 { board.go(to:center,animated:false) }
        else { board.applyZoom(z+(scale-z)*f,anchor:center,at:CGPoint(x:board.view.bounds.midX,y:board.view.bounds.midY)) }
    }

    private func finish(_ result: Result<Void,Error>) {
        link?.invalidate()
        link = nil
        continuation?.resume(with:result)
        continuation = nil
    }
}

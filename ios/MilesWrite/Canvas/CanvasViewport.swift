import PencilKit
import SwiftUI
import PDFKit

@MainActor
final class CanvasViewportState {
    fileprivate struct BoardViewportSample: Equatable {
        var zoom: CGFloat
        var center: CGPoint
        var size: CGSize
    }
    fileprivate var pinchCheckpointViewport: BoardViewportSample?
    fileprivate var endedPinchViewport: BoardViewportSample?
    fileprivate var readingScrollStart: BoardViewportSample?
    fileprivate var pinchStart: CGFloat = 1
    fileprivate var worldAnchor = CGPoint.zero
    fileprivate var measuredOrigin = CGPoint.zero
    fileprivate var measuredZoom: CGFloat = 1

    func cancelReadingScroll() { readingScrollStart = nil }
}

extension CanvasController {
    func alignInkSurface() {
        // Insets make empty space scrollable, but only contentSize gives
        // PencilKit a drawable region. Grow outside of an active stroke.
        if pages == nil, ready, !applyingViewport, !inkBusy {
            let size = InkLayout.expandedSize(canvas.contentSize, viewport: canvas.bounds)
            if size != canvas.contentSize {
                applyingViewport = true
                let offset = canvas.contentOffset
                UIView.performWithoutAnimation {
                    canvas.contentSize = size
                    if canvas.contentOffset != offset { canvas.contentOffset = offset }
                }
                applyingViewport = false
            }
        }
        guard inkSurface.bounds != canvas.bounds else { return }
        UIView.performWithoutAnimation { inkSurface.bounds = canvas.bounds }
    }

    func updateMargins() {
        if let pages {
            let z = canvas.zoomScale
            let width = NotePages.size.width * z
            let side = max(0, (canvas.bounds.width - width) / 2)
            let size = CGSize(width: width, height: pages.frame(pages.count - 1).maxY * z)
            let inset = UIEdgeInsets(top: topSpace, left: side, bottom: max(96, inlineText?.keyboardPadding ?? 0), right: side)
            if canvas.contentInset != inset { canvas.contentInset = inset }
            if canvas.contentSize != size { canvas.contentSize = size }
            return
        }
        // Only the positive edges use an expanding scroll extent. Never expose negative PencilKit space.
        // Respect the same signed coordinate range as .mileswrite. Increasing
        // contentInset does not allocate a full-size drawing or background.
        let edge: CGFloat = 98_000_000 * canvas.zoomScale
        if canvas.contentInset.bottom != edge {
            canvas.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: edge, right: edge)
        }
    }

    func setZoom(_ scale: CGFloat) {
        guard ready, !zoomingBoard, !inkBusy else { return }
        let focus = CGPoint(x: canvas.bounds.width / 2, y: canvas.bounds.height / 2)
        applyZoom(scale, anchor: boardCenter, at: focus)
    }

    // UIScrollView may report intermediate offsets during both the scale and
    // inset writes. Publish just the final anchored viewport to all renderers.
    func applyZoom(_ scale: CGFloat, anchor: CGPoint, at focus: CGPoint) {
        guard scale.isFinite, scale > 0, anchor.x.isFinite, anchor.y.isFinite,
              focus.x.isFinite, focus.y.isFinite else { return }
        viewport.cancelReadingScroll()
        let range = Board.magnification
        let z = min(range.upperBound, max(canvas.minimumZoomScale, scale))
        applyingViewport = true
        UIView.performWithoutAnimation {
            if canvas.zoomScale != z { canvas.setZoomScale(z, animated: false) }
            updateMargins()
            let actual = canvas.zoomScale
            canvas.setContentOffset(CGPoint(x: (anchor.x + inkOrigin.x) * actual - focus.x,
                                            y: (anchor.y + inkOrigin.y) * actual - focus.y), animated: false)
        }
        applyingViewport = false
        scrollViewDidZoom(canvas)
    }

    func beginBoardZoom(at focus: CGPoint) {
        guard ready, !zoomingBoard, focus.x.isFinite, focus.y.isFinite,
              Board.magnification.contains(canvas.zoomScale) else { return }
        viewport.cancelReadingScroll()
        DeviceEvents.record(.zoom)
        viewport.pinchCheckpointViewport = persistenceViewport
        viewport.endedPinchViewport = nil
        zoomingBoard = true
        viewport.pinchStart = canvas.zoomScale
        let offset = canvas.contentOffset
        viewport.worldAnchor = CGPoint(x: (worldOffset.x + focus.x) / viewport.pinchStart, y: (worldOffset.y + focus.y) / viewport.pinchStart)
        canvas.panGestureRecognizer.isEnabled = false
        canvas.setContentOffset(offset, animated: false)
    }

    func updateBoardZoom(scale: CGFloat, at focus: CGPoint, touches: Int) {
        // On lift the centroid can briefly be the remaining finger.
        guard zoomingBoard, touches == 2 else { return }
        applyZoom(viewport.pinchStart * scale, anchor: viewport.worldAnchor, at: focus)
    }

    func endBoardZoom() {
        guard zoomingBoard else { return }
        let offset = canvas.contentOffset
        UIView.performWithoutAnimation {
            canvas.panGestureRecognizer.isEnabled = true
            if canvas.contentOffset != offset { canvas.setContentOffset(offset, animated: false) }
        }
        zoomingBoard = false
        let before = viewport.pinchCheckpointViewport
        viewport.pinchCheckpointViewport = nil
        let actual = persistenceViewport
        viewport.endedPinchViewport = actual
        if let before, before == actual { return }
        changed(.viewport)
    }

    private var persistenceViewport: CanvasViewportState.BoardViewportSample? {
        let zoom = canvas.zoomScale, size = canvas.bounds.size, center = boardCenter
        guard Board.magnification.contains(zoom), !canvas.bounds.isEmpty,
              size.width.isFinite, size.height.isFinite, center.x.isFinite, center.y.isFinite else { return nil }
        return .init(zoom: zoom, center: center, size: size)
    }

    private func requestViewportCheckpointFromDelegate() {
        // The custom pinch owns its final checkpoint. UIKit can still report
        // intermediate offsets here, and repeat the exact terminal view later.
        guard !zoomingBoard else { return }
        if let ended = viewport.endedPinchViewport, ended == persistenceViewport { return }
        viewport.endedPinchViewport = nil
        changed(.viewport)
    }

    func checkpointViewportBeforeLeaving() {
        if !zoomingBoard {
            // UIKit can suspend before the drag or coast ends, even after
            // autosave has already committed an intermediate viewport.
            guard let start = viewport.readingScrollStart else { return }
            viewport.cancelReadingScroll()
            guard let now = persistenceViewport, now.zoom == start.zoom, now.size == start.size,
                  !canvas.isZooming, !inkBusy, !hasNativeContact, !typingOnCanvas,
                  moving == nil, transformSource == nil else { return }
            if now.center != start.center { trackPDFPage(interrupted: true) }
            // Inactive and background can sample different points in the same coast.
            if canvas.isDragging || canvas.isDecelerating { viewport.readingScrollStart = now }
            return
        }
        // Backgrounding or leaving can save before the recognizer sends end.
        // Preserve a real viewport at that point; an identical sample needs no write.
        let actual = persistenceViewport
        if let actual, actual == viewport.pinchCheckpointViewport { return }
        viewport.pinchCheckpointViewport = actual
        changed(.viewport)
    }

    func highlightSearch(_ bounds: CGRect) {
        let highlight = UIView(frame: bounds.offsetBy(dx: inkOrigin.x, dy: inkOrigin.y).insetBy(dx: -4, dy: -3).applying(
            CGAffineTransform(scaleX: canvas.zoomScale, y: canvas.zoomScale)))
        highlight.isUserInteractionEnabled = false
        highlight.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.38)
        highlight.layer.cornerRadius = 5
        canvas.addSubview(highlight)
        UIView.animate(withDuration: 0.45, delay: 1.6, options: [.allowUserInteraction],
                       animations: { highlight.alpha = 0 }, completion: { _ in highlight.removeFromSuperview() })
    }

    // A moved stroke keeps its
    // creation date, but its first sample must be mapped back to canvas coordinates.
    static func firstInkPoint(_ strokes: [PKStroke]) -> CGPoint? {
        var earliest: Date?
        var first: CGPoint?
        for stroke in strokes {
            if let earliest, stroke.path.creationDate >= earliest { continue }
            guard let sample = stroke.path.first else { continue }
            var location = sample.location
            if let mask = stroke.mask, !mask.contains(location) {
                guard let start = stroke.maskedPathRanges.first?.lowerBound else { continue }
                location = stroke.path.interpolatedPoint(at: start).location
            }
            let point = location.applying(stroke.transform)
            guard point.x.isFinite, point.y.isFinite else { continue }
            first = point
            earliest = stroke.path.creationDate
        }
        return first
    }

    func centerOnFirstInk(animated: Bool) {
        guard ready, !inkBusy, !zoomingBoard else { return }
        let point = Self.firstInkPoint(drawing.strokes) ?? blocks.first?.focusCenter ?? Board().center
        go(to: point, animated: animated)
    }

    func go(to center: CGPoint, animated: Bool = true) {
        viewport.cancelReadingScroll()
        canvas.setContentOffset(CGPoint(x: (center.x + inkOrigin.x) * canvas.zoomScale - canvas.bounds.width / 2,
                                         y: (center.y + inkOrigin.y) * canvas.zoomScale - canvas.bounds.height / 2), animated: animated)
    }

    var boardCenter: CGPoint {
        CGPoint(x: visible.midX, y: visible.midY)
    }
    var visible: CGRect {
        canvas.bounds.applying(CGAffineTransform(scaleX: 1 / canvas.zoomScale, y: 1 / canvas.zoomScale))
            .offsetBy(dx: -inkOrigin.x, dy: -inkOrigin.y)
    }

    private func measureViewportChange() {
        let zoom = canvas.zoomScale, origin = canvas.bounds.origin
        guard ready, zoom != viewport.measuredZoom || origin != viewport.measuredOrigin else { return }
        let scaling = zoomingBoard || zoom != viewport.measuredZoom
        let distance = hypot(origin.x - viewport.measuredOrigin.x, origin.y - viewport.measuredOrigin.y)
        viewport.measuredOrigin = origin
        viewport.measuredZoom = zoom
        meter.tick(lowPower: lowPower, action: scaling ? .zoom : .pan, distance: distance)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !applyingViewport else { return }
        positionObjects()
        measureViewportChange()
        requestViewportCheckpointFromDelegate()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !applyingViewport, Board.magnification.contains(scrollView.zoomScale) else { return }
        measureViewportChange()
        trace.zoom = canvas.zoomScale
        let percent = Int((scrollView.zoomScale * 100).rounded())
        if percent != zoomPercent { publishZoom(percent) }
        positionObjects()
        requestViewportCheckpointFromDelegate()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === canvas else { return }
        viewport.readingScrollStart = ready && !inkBusy && !zoomingBoard ? persistenceViewport : nil
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        viewport.cancelReadingScroll()
        trackPDFPage()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        viewport.cancelReadingScroll()
        trackPDFPage()
    }

    func resetViewportMeasurement() {
        viewport.measuredOrigin = canvas.bounds.origin
        viewport.measuredZoom = canvas.zoomScale
    }

    func notePinchSnapshot() {
        if zoomingBoard { viewport.pinchCheckpointViewport = persistenceViewport }
    }
}

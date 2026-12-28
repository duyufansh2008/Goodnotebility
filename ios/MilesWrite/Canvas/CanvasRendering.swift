import Combine
import PencilKit
import SwiftUI
import PDFKit

@MainActor
final class CanvasRenderState {
    private var videoVisible = false
    fileprivate var video: CanvasVideoPlayback?

    func setVideoVisible(_ visible: Bool) {
        videoVisible = visible
        video?.setVisible(visible)
    }

    func mountVideo() -> CanvasVideoPlayback {
        video?.setVisible(false)
        let session = CanvasVideoPlayback(visible: videoVisible)
        video = session
        return session
    }

    fileprivate var activeSurface: (id: String, host: UIViewController)?
    fileprivate var hosts = [String: UIHostingController<BlockLayer>]()
    fileprivate let pdfPages = CanvasPDFPages()
    fileprivate var questionCards = [String: TutorMistake]()
    fileprivate var questionMatches: Set<String>?
    fileprivate var questionButtons = [String: UIButton]()

    // Finish traversing both dictionaries before unloading mutates them.
    // A stable frame needs no copy or union of the mounted keys.
    static func departedIDs(_ candidates: [(Int, BoardBlock)], hosts: some Collection<String>,
                            pdfs: some Collection<String>) -> Set<String> {
        guard !hosts.isEmpty || !pdfs.isEmpty else { return [] }
        guard !candidates.isEmpty else { return Set(hosts).union(pdfs) }
        let visible: Set<String>? = candidates.count > 1 ? Set(candidates.lazy.map { $0.1.id }) : nil
        func departed(_ id: String) -> Bool {
            if let visible { return !visible.contains(id) }
            return candidates.first?.1.id != id
        }
        var removed = Set<String>()
        func record(_ id: String) {
            // A page jump can replace every host. Allocate once on the first
            // departure, leaving a stationary viewport allocation-free here.
            if removed.isEmpty { removed.reserveCapacity(hosts.count + pdfs.count) }
            removed.insert(id)
        }
        for id in hosts where departed(id) { record(id) }
        for id in pdfs where departed(id) { record(id) }
        return removed
    }
}

extension CanvasController {
    func setPDFCoveredByShelf(_ covered: Bool) {
        guard rendering.pdfPages.coveredByShelf != covered else { return }
        rendering.pdfPages.setCoveredByShelf(covered)
        if !covered, ready { positionObjects() }
    }

    // The object hosts sit below PencilKit and intentionally ignore touches.
    // Put just the disclosure control above the canvas in screen coordinates.
    private func positionQuestionButton(_ id: String, layer: UIView, depth: Int, memo: Bool = false) {
        let button: UIButton
        if let existing = rendering.questionButtons[id] { button = existing }
        else {
            button = UIButton(type: .system)
            button.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
            button.accessibilityLabel = memo ? String(localized:"展开便签",table:"Assistant") : String(localized: "展开题目", table: "Questions")
            button.accessibilityIdentifier = "expand-" + id
            button.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.94)
            button.layer.cornerRadius = 15
            button.addAction(UIAction { [weak self] _ in
                guard let self, !self.inkBusy else { return }
                if memo {
                    guard self.ready, self.blocks.contains(where: { $0.id == id && $0.liveMemo != nil }) else { return }
                    self.expandedMemoID = self.expandedMemoID == id ? nil : id
                    return
                }
                guard self.rendering.questionCards[id] != nil,
                      self.rendering.questionMatches?.contains(id) != false else { return }
                self.selected = id
                self.openSelected = true
            }, for: .primaryActionTriggered)
            view.addSubview(button)
            rendering.questionButtons[id] = button
        }
        let z = max(0.01, canvas.zoomScale)
        let inset = max(24 / z, 25)
        button.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        let center = memo ? CGPoint(x:max(layer.bounds.midX,layer.bounds.maxX-inset),y:layer.bounds.midY)
            : CGPoint(x: layer.bounds.maxX - inset, y: layer.bounds.maxY - inset)
        button.center = layer.convert(center, to:view)
        button.layer.zPosition = 20 + CGFloat(depth)
        button.isHidden = layer.isHidden || (!memo && (layer.bounds.width * z < 90 || layer.bounds.height * z < 60))
    }
    /// Both PencilKit's render bounds and image(from:scale:) use the live
    /// drawing's coordinates. Neither the viewport's zoom nor its offset
    /// belongs in this conversion: the input is already a world rectangle.
    func nativeInkRect(_ world: CGRect) -> CGRect {
        world.offsetBy(dx: inkOrigin.x, dy: inkOrigin.y)
    }

    func stopSurface() {
        guard let surface = rendering.activeSurface else { return }
        rendering.video?.setVisible(false)
        rendering.video = nil
        rendering.hosts[surface.id]?.view.isHidden = false
        surface.host.willMove(toParent: nil)
        surface.host.view.removeFromSuperview()
        surface.host.removeFromParent()
        rendering.activeSurface = nil
    }

    private static let blockIndexThreshold = 32

    private func movingIndex(for id: String) -> Int? {
        guard blocks.count >= Self.blockIndexThreshold else { return blocks.firstIndex { $0.id == id } }
        if let slot = movingSlot, slot.id == id {
            guard let i = slot.index else { return nil }
            if blocks.indices.contains(i), blocks[i].id == id { return i }
        }
        let i = blocks.firstIndex { $0.id == id }
        movingSlot = (id, i)
        return i
    }

    // Match displayedBlocks.first without copying all blocks to append a live draft.
    func dragOriginal(for id: String) -> BoardBlock? {
        if let i = movingIndex(for: id) { return blocks[i] }
        return recordingDraft?.id == id ? recordingDraft : nil
    }

    func candidates(in rect: CGRect, includeMoving: Bool = false) -> [(Int, BoardBlock)] {
        // Keep a linear fast path for the typical small board. A drag changes
        // only its preview, never the index of committed world coordinates.
        if blockIndex == nil, blocks.count >= Self.blockIndexThreshold {
            blockIndex = CanvasSpatialIndex(blocks.map(\.canvasBounds))
        }
        var indices = blockIndex?.candidates(in: rect) ?? Array(blocks.indices)
        if includeMoving, blockIndex != nil, let moving, moving.id != recordingDraft?.id,
           let index = movingIndex(for: moving.id), !indices.contains(index) {
            indices.append(index)
        }
        if let matches = rendering.questionMatches {
            indices.removeAll { rendering.questionCards[blocks[$0].id] != nil && !matches.contains(blocks[$0].id) }
        }
        indices.removeAll { i in
            guard let tag = blocks[i].liveMemo, let source = tag.document, let page = tag.page,
                  let pdf = blocks.first(where:{ $0.id == source && $0.kind == .pdf && !$0.continuousPDF }) else { return false }
            return !Documents.spreadRange(pdf.page,count:Documents.pageCount(pdf),mode:pdf.mode).contains(page)
        }
        var result = indices.map { ($0, blocks[$0]) }
        if let recordingDraft { result.append((blocks.count, recordingDraft)) }
        return result
    }

    func positionObjects() {
        guard !applyingViewport, Board.magnification.contains(canvas.zoomScale),
              canvas.bounds.midX.isFinite, canvas.bounds.midY.isFinite else { return }
        constrainPages()
        alignInkSurface()
        if let surface = rendering.activeSurface,
           surface.id != selected || instrument != .move || (activeBlock?.kind != .video && activeBlock?.exerciseCode == nil) {
            stopSurface()
        }
        background.position(canvas, offset: worldOffset)
        tutorGhost.position(in:self)
        viewportChanges.send()
        positionCanvasText()
        guard !blocks.isEmpty || recordingDraft != nil else { return }
        let z = canvas.zoomScale
        let screen = visible
        let viewport = screen.insetBy(dx: -120/z, dy: -120/z)
        let visibleItems = candidates(in: viewport, includeMoving: true)
        let departed = CanvasRenderState.departedIDs(visibleItems, hosts: rendering.hosts.keys,
                                                     pdfs: rendering.pdfPages.mountedIDs)
        for id in departed { unload(id) }
        for (depth, item) in visibleItems {
            if item.pdfSizes != nil {
                rendering.pdfPages.position(item, in: viewport, screen: screen, depth: CGFloat(depth),
                                  canvas: canvas, offset: worldOffset, objects: objects, view: view,
                                  moving: moving, selected: selected)
                continue
            }
            let current = moving.flatMap { $0.id == item.id ? $0 : nil } ?? item
            let rect = current.frame
            guard viewport.intersects(current.canvasBounds) else {
                unload(item.id)
                continue
            }
            if rendering.hosts[item.id] == nil { mount(item) }
            guard let layer = rendering.hosts[item.id]?.view else { continue }
            layer.isHidden = item.id == editingGraphID || item.id == inlineText?.seed.id
            layer.layer.zPosition = CGFloat(depth)
            // The SwiftUI root still describes the committed block during a
            // gesture. Scale that view without clipping it to a new layout.
            layer.bounds = CGRect(origin: .zero, size: item.frame.size)
            layer.center = CGPoint(x: rect.midX * z - worldOffset.x, y: rect.midY * z - worldOffset.y)
            layer.transform = CGAffineTransform(rotationAngle: current.rotation)
                .scaledBy(x: z * rect.width / item.frame.width, y: z * rect.height / item.frame.height)
            if rendering.questionCards[item.id] != nil || item.liveMemo != nil {
                positionQuestionButton(item.id,layer:layer,depth:depth,memo:item.liveMemo != nil)
            }
            if item.id != inlineText?.seed.id && (item.kind == .video || item.exerciseCode != nil) && item.id == selected && instrument == .move {
                if rendering.activeSurface == nil {
                    let host: UIViewController
                    if item.kind == .video {
                        host = UIHostingController(rootView: BoardVideoPlayer(block: item, playback: rendering.mountVideo()))
                    } else { host = UIHostingController(rootView: BlockContent(block: item)) }
                    host.view.backgroundColor = .clear
                    addChild(host)
                    view.addSubview(host.view)
                    host.didMove(toParent: self)
                    rendering.activeSurface = (item.id, host)
                }
                if let surface = rendering.activeSurface?.host.view {
                    if item.exerciseCode != nil { layer.isHidden = true }
                    surface.bounds = CGRect(origin: .zero, size: CGSize(width: max(1, item.frame.width - 24), height: max(1, item.frame.height - 24)))
                    surface.center = layer.center
                    surface.transform = layer.transform
                }
            }
        }
    }

    func unload(_ id: String) {
        rendering.questionButtons.removeValue(forKey: id)?.removeFromSuperview()
        rendering.pdfPages.unload(id)
        if rendering.activeSurface?.id == id { stopSurface() }
        if let host = rendering.hosts.removeValue(forKey: id) {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
    }
    func refresh(_ id: String?) {
        guard let id, rendering.hosts[id] != nil, let item = displayedBlocks.first(where: { $0.id == id }),
              item.pdfSizes == nil else { return }
        mount(item)
    }

    // Question faces are resolved from the scoped ledger. The editable
    // document only contains the geometry and the user's own ink / notes.
    func filterQuestions(_ matching: Set<String>?) {
        rendering.questionMatches = matching
        positionObjects()
        for id in Array(rendering.hosts.keys) where rendering.questionCards[id] != nil { refresh(id) }
    }

    func displayQuestions(_ cards: [TutorMistake], matching: Set<String>?) {
        guard ready else { return }
        rendering.questionMatches = matching
        rendering.questionCards = Dictionary(uniqueKeysWithValues: cards.map { ($0.faceID, $0) })
        let removed = blocks.filter { $0.id.hasPrefix("q-") && rendering.questionCards[$0.id] == nil }
        let existing = Set(blocks.map(\.id))
        let additions = cards.filter { !existing.contains($0.faceID) }
        if !removed.isEmpty || !additions.isEmpty {
            var layout = blocks.filter { !$0.id.hasPrefix("q-") || rendering.questionCards[$0.id] != nil }
            for item in removed {
                unload(item.id)
                if selected == item.id { selected = nil }
            }
            if !removed.isEmpty {
                // Do not let undo recreate a layout whose record was deleted.
                history.removeAllActions()
                updateHistory()
            }
            if !additions.isEmpty {
                QuestionLayout.place(additions, into: &layout, drawing: drawing)
            }
            blockIndex = nil
            replaceBlockList(layout)
            changed(.content(scope: .all))
        }
        for id in Array(rendering.hosts.keys) where rendering.questionCards[id] != nil { refresh(id) }
        positionObjects()
    }

    func mount(_ item: BoardBlock) {
        let id = item.id
        if let surface = rendering.activeSurface, surface.id == id,
           let exercise = surface.host as? UIHostingController<BlockContent> {
            exercise.rootView = BlockContent(block: item)
        }
        let layer = BlockLayer(item: item, selected: selected == id, voice: voice,
                               question: rendering.questionCards[id], scope: practiceScope, dimmed: rendering.questionMatches?.contains(id) == false)
        if let host = rendering.hosts[id] { host.rootView = layer; return }
        let host = UIHostingController(rootView: layer)
        host.view.backgroundColor = .clear
        addChild(host)
        objects.addSubview(host.view)
        host.didMove(toParent: self)
        rendering.hosts[id] = host
    }

    func hit(_ p: CGPoint, reading: Bool = false) -> BoardBlock? {
        resolveHit(p, reading: reading) { item, _ in item }
    }

    /// The dwell offer needs the row of the page under the viewport centre,
    /// not necessarily the stored reading page. Use the same strip that hit it.
    func readingHit(_ p: CGPoint) -> (file: BoardBlock, focusFrame: CGRect)? {
        resolveHit(p, reading: true) { item, strip in
            (item, strip?.row(at: item.page) ?? item.frame)
        }
    }

    private func resolveHit<Result>(_ p: CGPoint, reading: Bool,
                                    result: (BoardBlock, PDFPageStrip?) -> Result) -> Result? {
        let contact = CGRect(origin: p, size: .zero).insetBy(dx: -0.001, dy: -0.001)
        for (_, candidate) in candidates(in: contact).reversed() {
            var item = candidate
            if item.pdfSizes != nil {
                let layout = rendering.pdfPages.strip(for: item)
                let local = p.applying(item.worldToPDF)
                guard let page = reading ? layout.readingPage(at: local) : layout.hit(local) else { continue }
                item.page = page
                return result(item, layout)
            }
            let delta = CGPoint(x: p.x - item.frame.midX, y: p.y - item.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -item.rotation))
            if abs(delta.x) <= item.frame.width / 2 && abs(delta.y) <= item.frame.height / 2 { return result(item, nil) }
        }
        return nil
    }

    // During window changes the dock can outlive the drawing surface. Never
    // ask UIKit or PencilKit to render an empty or non-finite viewport.
    func tutorSnapshot() -> UIImage? {
        guard isViewLoaded, view.window != nil, canvas.zoomScale.isFinite, canvas.zoomScale > 0,
              Self.canCapture(view.bounds), Self.canCapture(visible) else { return nil }
        return snapshot()
    }

    static func canCapture(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0 &&
            rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
    }

    func snapshot() -> UIImage {
        let bounds = view.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, 1400 / max(1, bounds.width, bounds.height))
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            background.drawHierarchy(in: bounds, afterScreenUpdates: true)
            // A remote assistant may receive this snapshot. Never include a recording thumbnail or title.
            let privateViews = rendering.hosts.values.compactMap { host -> UIView? in
                guard host.rootView.item.kind == .recording, let face = host.viewIfLoaded,
                      !face.isHidden else { return nil }
                return face
            }
            for view in privateViews { view.isHidden = true }
            objects.drawHierarchy(in: bounds, afterScreenUpdates: true)
            for view in privateViews { view.isHidden = false }
            if let surface = rendering.activeSurface, surface.host is UIHostingController<BlockContent>,
               let content = surface.host.view {
                let context = UIGraphicsGetCurrentContext()!
                context.saveGState()
                context.translateBy(x: content.center.x, y: content.center.y)
                context.concatenate(content.transform)
                content.drawHierarchy(in: content.bounds.offsetBy(dx: -content.bounds.midX, dy: -content.bounds.midY),
                                      afterScreenUpdates: true)
                context.restoreGState()
            }
            // Capture the exact display ink (including overlapping markers,
            // native masks and dark-paper substitutions) without rewriting
            // the live palette or materializing the offscreen world drawing.
            let imageInk = canvas.drawing
            let inkRect = nativeInkRect(visible)
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                imageInk.image(from: inkRect, scale: format.scale * canvas.zoomScale).draw(in: bounds)
            }
        }
    }
}

extension CanvasController {
    func questionCard(_ id: String) -> TutorMistake? { rendering.questionCards[id] }
    func isQuestionButton(_ hit: UIView) -> Bool {
        rendering.questionButtons.values.contains { hit === $0 || hit.isDescendant(of: $0) }
    }
    var hasActiveSurface: Bool { rendering.activeSurface != nil }
    func invalidateDocumentLayout(_ id: String) { rendering.pdfPages.invalidateLayout(id) }
}

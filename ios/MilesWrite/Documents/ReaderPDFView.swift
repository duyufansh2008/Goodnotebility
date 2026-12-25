import PDFKit
import PencilKit
import SwiftUI

@MainActor
final class ReaderPosition {
    weak var view: PDFView?
    private var destination: PDFDestination?
    private var scale: CGFloat = 0
    func capture() {
        destination = view?.currentDestination
        scale = view?.scaleFactor ?? 0
    }
    func restore() {
        defer { destination = nil }
        guard let view, let destination, let page = destination.page,
              page.document === view.document, scale > 0 else { return }
        view.scaleFactor = scale
        view.go(to: destination)
    }
}

struct ReaderMark: Equatable {
    let page: Int
    let bounds: CGRect
}

struct PDFReader: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int
    let mode: String
    let ink: [Int: Data]
    let position: ReaderPosition
    let mark: ReaderMark?

    @MainActor
    final class Coordinator: NSObject, PDFPageOverlayViewProvider {
        let selection: Binding<Int>
        nonisolated let ink: [Int: Data]
        private weak var observedView: PDFView?
        var updating = false
        private var mark: ReaderMark?
        private var overlays: [Int: (image: WeakImage, size: CGSize)] = [:]
        private final class WeakImage {
            weak var view: UIImageView?
            init(_ view: UIImageView) { self.view = view }
        }

        func select(_ value: ReaderMark?) {
            guard value != mark else { return }
            mark = value
            overlays = overlays.filter { $0.value.image.view != nil }
            for (page, overlay) in overlays {
                if let view = overlay.image.view { highlight(view, at: page, size: overlay.size) }
            }
        }

        private func highlight(_ view: UIImageView, at index: Int, size: CGSize) {
            view.viewWithTag(4137)?.removeFromSuperview()
            guard let mark, mark.page == index, size.width > 0, size.height > 0 else { return }
            let rect = mark.bounds.insetBy(dx: -4, dy: -3).intersection(CGRect(origin: .zero, size: size))
            guard !rect.isNull, !rect.isEmpty else { return }
            let highlight = UIView(frame: rect.applying(.init(scaleX: view.bounds.width / size.width, y: view.bounds.height / size.height)))
            highlight.tag = 4137
            highlight.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.32)
            highlight.layer.cornerRadius = 4
            highlight.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin,
                                          .flexibleRightMargin, .flexibleWidth, .flexibleHeight]
            view.addSubview(highlight)
        }

        @objc func turn(_ gesture: UISwipeGestureRecognizer) {
            guard let view = gesture.view as? PDFView, let document = view.document,
                  view.scaleFactor <= view.scaleFactorForSizeToFit * 1.05 else { return }
            let index = selection.wrappedValue
            let target = index - index % 2 + (gesture.direction == .left ? 2 : -2)
            guard (0..<document.pageCount).contains(target) else { return }
            selection.wrappedValue = target
        }

        init(_ page: Binding<Int>, _ ink: [Int: Data]) {
            selection = page
            self.ink = ink
        }
        // PDFView asks for an overlay synchronously during UIKit layout. Its
        // Objective-C protocol is not actor-annotated. If called off-main there
        // is no safe synchronous UIView result; a valid layout call stays inline.
        nonisolated func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard Thread.isMainThread, let document = page.document else { return nil }
            let index = document.index(for: page)
            guard index != NSNotFound, let bytes = ink[index] else { return nil }
            let documentID = ObjectIdentifier(document)
            let size = Documents.pageSize(page)
            return MainActor.assumeIsolated {
                guard let current = view.document, ObjectIdentifier(current) == documentID else { return nil }
                return makeOverlay(bytes, at: index, size: size)
            }
        }

        private func makeOverlay(_ bytes: Data, at index: Int, size: CGSize) -> UIView? {
            guard let drawing = try? PKDrawing(data: bytes) else { return nil }
            let density = min(3, 2048 / max(1, size.width, size.height))
            let image = drawing.image(from: CGRect(origin: .zero, size: size), scale: density)
            let overlay = UIImageView(image: image)
            overlay.isUserInteractionEnabled = false
            overlays[index] = (WeakImage(overlay), size)
            highlight(overlay, at: index, size: size)
            return overlay
        }

        func observePages(in view: PDFView) {
            observedView = view
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)),
                                                   name: .PDFViewPageChanged, object: view)
        }

        func stopObservingPages() {
            let view = observedView
            observedView = nil
            NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: view)
        }

        @objc nonisolated func changed(_ notification: Notification) {
            guard let sender = notification.object as? PDFView else { return }
            let source = ObjectIdentifier(sender)
            // NotificationCenter runs selectors on the posting thread. Preserve
            // inline suppression for notifications posted by updateUIView.
            if Thread.isMainThread {
                MainActor.assumeIsolated { updateSelection(from: source) }
            } else {
                Task { @MainActor [weak self] in self?.updateSelection(from: source) }
            }
        }

        private func updateSelection(from source: ObjectIdentifier) {
            guard !updating, let view = observedView, ObjectIdentifier(view) == source,
                  let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            let selected = selection.wrappedValue
            guard index != NSNotFound, selected != index else { return }
            // PDFKit can report the leading page again when the ink overlay is
            // rebuilt. Keep the chosen side until we leave the spread or zoom
            // and pan the selected page out of the continuous viewport.
            if index / 2 == selected / 2 {
                if view.displayMode == .twoUp { return }
                if view.displayMode == .twoUpContinuous {
                    let fit = view.scaleFactorForSizeToFit
                    guard fit > 0, view.scaleFactor > fit * 1.05,
                          !view.visiblePages.contains(where: { document.index(for: $0) == selected }) else { return }
                }
            }
            selection.wrappedValue = index
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($page, ink) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        position.view = view
        view.displayMode = mode == "double" ? .twoUpContinuous : mode == "flip" ? .twoUp : .singlePageContinuous
        view.displaysAsBook = false
        view.pageOverlayViewProvider = context.coordinator
        view.displayDirection = mode == "flip" ? .horizontal : .vertical
        view.autoScales = true
        if mode == "flip" {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.turn(_:)))
                swipe.direction = direction
                swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                view.addGestureRecognizer(swipe)
            }
        }
        context.coordinator.observePages(in: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        context.coordinator.select(mark)
        if view.document !== document { view.document = document }
        guard (0..<document.pageCount).contains(page) else { return }
        let start = mode == "flip" ? page - page % 2 : page
        if let target = document.page(at: start), target !== view.currentPage { view.go(to: target) }
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        coordinator.stopObservingPages()
    }
}

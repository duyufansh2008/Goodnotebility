import PDFKit
import PencilKit
import SwiftUI
import UIKit

/// An isolated display of one physical worksheet leaf. This does not contain
/// assistant provenance, make a copy of the notebook, or commit a mark.
@MainActor
enum TutorNativePDFPlacementRenderer {
    enum Refusal: Error, Equatable { case source, selection, glyph }

    struct Page {
        let source: BoardBlock
        let leaf: Int
        let display: CGRect
        let toWorld: CGAffineTransform
        let viewport: CGRect
        let sheets: NotePages?
        let baseline: UIImage
        fileprivate let copy: BoardBlock
        fileprivate let above: [BoardBlock]
        fileprivate let document: PDFDocument
    }

    struct Mark {
        let regionInDisplay: CGRect
        let regionInWorld: CGRect
        let displayInk: PKDrawing
        let ownedInk: PKDrawing
        let raster: UIImage
        let answerUTF8: Data
    }

    static func page(source: BoardBlock, leaf: Int, board: Board, viewport: CGRect) throws -> Page {
        guard source.kind == .pdf, source.page == leaf, source.rotation == 0,
              source.pdfSizes?.indices.contains(leaf) == true,
              let data = source.data, data.count <= 16 * 1024 * 1024,
              let slot = board.blocks.firstIndex(of: source),
              board.blocks.filter({ $0.id == source.id }).count == 1,
              board.drawing.strokes.count <= 4096, finite(viewport),
              let layout = Documents.tutorPDFLayout(page: leaf, in: source),
              !layout.document.isEncrypted, layout.document.documentRef?.isEncrypted == false,
              Documents.permitsPDFExtraction(layout.document), layout.document.allowsCommenting,
              let native = layout.document.page(at: leaf), native.rotation == 0, native.annotations.isEmpty
        else { throw Refusal.source }

        let display = CGRect(origin: .zero, size: Documents.pageSize(native))
        let transform = layout.toWorld
        let frame = display.applying(transform)
        guard transform.b == 0, transform.c == 0, transform.a > 0, transform.d > 0,
              finite(display), finite(frame), frame.intersects(viewport)
        else { throw Refusal.source }
        let above = Array(board.blocks.dropFirst(slot + 1))
        guard !above.contains(where: {
            ($0.kind == .pdf && $0.pdfSizes != nil) || !finite($0.canvasBounds) || $0.canvasBounds.intersects(frame)
        }) else { throw Refusal.source }
        var copy = source
        var remaining = board.drawing
        try Documents.collectPageInk(&copy, drawing: &remaining, above: above)
        guard remaining.strokes.allSatisfy({ finite($0.renderBounds) && !$0.renderBounds.intersects(frame) })
        else { throw Refusal.source }
        if let data = copy.pageInk?[leaf] { _ = try PKDrawing(data: data) }
        // The document keeps its original complete bytes; single selects one
        // leaf for PDFKit drawing and does not split or re-serialize the file.
        copy.mode = "single"
        copy.page = leaf
        guard let image = raster(copy, document: layout.document)
        else { throw Refusal.source }
        return Page(source: source, leaf: leaf, display: display, toWorld: transform,
                    viewport: viewport, sheets: board.pages, baseline: image,
                    copy: copy, above: above, document: layout.document)
    }

    static func displaySelection(_ selection: CGRect, fitted: CGRect, on page: Page) throws -> CGRect {
        guard finite(selection), finite(fitted), fitted.insetBy(dx: 1, dy: 1).contains(selection)
        else { throw Refusal.selection }
        let a = page.display.width / fitted.width, b = page.display.height / fitted.height
        let local = CGRect(x: (selection.minX - fitted.minX) * a, y: (selection.minY - fitted.minY) * b,
                           width: selection.width * a, height: selection.height * b)
        guard finite(local), page.display.contains(local)
        else { throw Refusal.selection }
        return local
    }

    static func supportsAnswer(_ answer: String) -> Bool {
        // Existing built-in handwriting paths only; no personal samples, no
        // decoding of model geometry, and no silent replacements/substrings.
        (1...12).contains(answer.count) && answer.first != " " && answer.last != " " &&
            answer.utf8.allSatisfy { $0 == 32 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) } &&
            answer.allSatisfy { $0 == " " || TutorNib.strokes[$0] != nil }
    }

    static func mark(_ answer: String, in region: CGRect, on page: Page) throws -> Mark {
        guard supportsAnswer(answer) else { throw Refusal.glyph }
        let world = region.applying(page.toWorld)
        let inset = region.insetBy(dx: 14, dy: 14)
        guard finite(region), finite(inset), page.display.insetBy(dx: 2, dy: 2).contains(region),
              CanvasController.permitsPDFAnnotationRegion(world, leaf: page.display.applying(page.toWorld),
                                                          viewport: page.viewport, sheets: page.sheets)
        else { throw Refusal.selection }
        // TutorNib.write uses this grid unit. Do not shrink a letter or
        // digit until its separate strokes collapse under the fixed 4pt pen.
        let unit = min(inset.height / 9, inset.width / CGFloat(answer.count * 6))
        guard unit >= 5 else { throw Refusal.selection }
        let prior = try (page.copy.pageInk?[page.leaf]).map { try PKDrawing(data: $0) } ?? PKDrawing()
        guard prior.strokes.allSatisfy({ finite($0.renderBounds) && !$0.renderBounds.intersects(region) })
        else { throw Refusal.selection }

        let glyphs: [[CGPoint]]
        do { glyphs = try TutorNib.write(answer, in: inset, alphabet: [:]) }
        catch { throw Refusal.glyph }
        guard (1...64).contains(glyphs.count) else { throw Refusal.glyph }
        let date = Date()
        let paths = try glyphs.map { line -> PKStroke in
            guard (2...128).contains(line.count), line.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
            else { throw Refusal.glyph }
            let controls = line.enumerated().map { i, point in
                PKStrokePoint(location: point, timeOffset: Double(i) / 60, size: CGSize(width: 4, height: 4),
                              opacity: 1, force: 1, azimuth: .pi / 5, altitude: .pi / 2)
            }
            // TutorNib.stroke uses pencil/monoline. Reuse the real glyph's
            // point paths with the exact fixed native pen required by V3.
            return PKStroke(ink: PKInk(.pen, color: .black),
                            path: PKStrokePath(controlPoints: controls, creationDate: date))
        }
        let ink = PKDrawing(strokes: paths)
        let safe = region.insetBy(dx: 8, dy: 8)
        guard paths.allSatisfy({ finite($0.renderBounds) && safe.contains($0.renderBounds) })
        else { throw Refusal.selection }

        // Reuse the precise production point-to-physical-page conversion for
        // the displayed addition too, not a separate glyph rendering.
        var detached = ink.transformed(using: page.toWorld)
        var probe = page.source
        probe.pageInk = nil
        guard try Documents.collectPageInk(&probe, drawing: &detached, above: page.above),
              detached.strokes.isEmpty, probe.pageInk?.count == 1,
              let bytes = probe.pageInk?[page.leaf]
        else { throw Refusal.selection }
        let owned = try PKDrawing(data: bytes)
        guard owned.strokes.count == ink.strokes.count,
              owned.strokes.allSatisfy({ safe.contains($0.renderBounds) })
        else { throw Refusal.selection }
        var composite = page.copy
        composite.setReaderMarkup(PKDrawing(strokes: prior.strokes + owned.strokes).dataRepresentation(), at: page.leaf)
        guard let preview = raster(composite, document: page.document), preview.size == page.baseline.size
        else { throw Refusal.source }
        return Mark(regionInDisplay: region, regionInWorld: world, displayInk: ink, ownedInk: owned,
                    raster: preview, answerUTF8: Data(answer.utf8))
    }

    private static func raster(_ block: BoardBlock, document: PDFDocument) -> UIImage? {
        guard let image = Documents.preview(block, maxSize: CGSize(width: 1500, height: 1500), cachedPDF: document),
              let pixels = image.cgImage, pixels.width > 1, pixels.height > 1
        else { return nil }
        return image
    }

    fileprivate static func finite(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && min(rect.width, rect.height) > 0 &&
            [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
    }
}

/// Native content for the owned UIKit host. It revalidates the same accepted
/// literal row, then gets a new explicit text and region choice. It neither
/// queries the model nor turns a reference into write authority.
@MainActor
struct TutorNativePDFPlacementPreview: UIViewControllerRepresentable {
    struct Copy {
        let instructions: String
        let pick: String
        let chooseArea: String
        let invalidText: String
        let clipped: String
        let unsupported: String
        let visualOnly: String
        let selected: String
        let save: String
        let cancel: String
        let close: String
        let saved: String
        let unknown: String

        static var current: Self {
            Self(instructions: String(localized: "选中要写的短文字，再点「使用选中文字」。", table: "TutorPlacement"),
                 pick: String(localized: "使用选中文字", table: "TutorPlacement"),
                 chooseArea: String(localized: "在原页空白处拖一个框。此时还未写入。", table: "TutorPlacement"),
                 invalidText: String(localized: "目前只能写入 1 至 12 个英文字母、数字或其间的空格。", table: "TutorPlacement"),
                 clipped: String(localized: "这里放不下，或已有笔迹。请在同页另选空白处。", table: "TutorPlacement"),
                 unsupported: String(localized: "这次操作无法继续。", table: "TutorPlacement"),
                 visualOnly: String(localized: "选区需要看见原页。你仍可回到助教查看答案。", table: "TutorPlacement"),
                 selected: String(localized: "预览，尚未写入。确认后只批注这一页。", table: "TutorPlacement"),
                 save: String(localized: "写入这一页", table: "TutorPlacement"),
                 cancel: String(localized: "取消"),
                 close: String(localized: "关闭"),
                 saved: String(localized: "所选文字已保存为本页批注。", table: "TutorPlacement"),
                 unknown: String(localized: "未能确认是否已保存。请先查看原页，不要重复写入。", table: "TutorPlacement"))
        }
    }

    /// The full literal row (never a guessed excerpt) is allowed only when it
    /// can be shown in this bounded read-only selection view.
    static func canDisplayAnswer(_ answer: String) -> Bool {
        (1...16_384).contains(answer.utf8.count)
    }

    static func answerSelectionRanges(in textView: UITextView) -> [NSRange] {
        if #available(iOS 26.0, *) { return textView.selectedRanges }
        return [textView.selectedRange]
    }

    static func explicitlySelectedText(in answer: String, visibleText: String, ranges: [NSRange]) -> String? {
        // Natural Selection can display multiple logical slices of bidirectional
        // text. Never substitute their union or pick the first of several.
        guard ranges.count == 1, let range = ranges.first,
              range.location >= 0, range.location != NSNotFound, (1...12).contains(range.length),
              canDisplayAnswer(answer), range.location <= answer.utf16.count - range.length,
              visibleText.utf8.elementsEqual(answer.utf8),
              let literal = Range(range, in: answer)
        else { return nil }
        let selected = String(answer[literal])
        return TutorNativePDFPlacementRenderer.supportsAnswer(selected) ? selected : nil
    }

    let host: TutorPlacementUIKitHost
    let ticket: TutorPlacementUIKitHost.Ticket
    let editor: CanvasController
    let source: BoardBlock
    let leaf: Int
    let acceptedAnswer: String
    let stillShowsAcceptedAnswer: @MainActor () -> Bool
    let copy: Copy

    func makeUIViewController(context: Context) -> Controller { Controller(self) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    @MainActor
    final class Controller: UIViewController, UITextViewDelegate {
        private let input: TutorNativePDFPlacementPreview
        private let surface = TutorNativePDFSelectionSurface()
        private let status = UILabel()
        private let heading = UILabel()
        private let answer = UITextView()
        private let pick = UIButton(type: .system)
        private let excerpt = UILabel()
        private let confirmSeat = UIView()
        private let cancel = UIButton(type: .system)
        private weak var confirm: UIButton?
        private var page: TutorNativePDFPlacementRenderer.Page?
        private var snapshot: Board?
        private var revision: Int?
        private var result: TutorNativePDFPlacementRenderer.Mark?
        private var seal: TutorPlacementUIKitHost.PDFDisplayedSelection?
        private var picked: String?
        private var mounted = false

        init(_ input: TutorNativePDFPlacementPreview) {
            self.input = input
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { return nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .systemBackground
            heading.font = .preferredFont(forTextStyle: .headline)
            heading.adjustsFontForContentSizeCategory = true
            heading.numberOfLines = 0
            heading.accessibilityTraits.insert(.header)
            answer.font = .preferredFont(forTextStyle: .body)
            answer.adjustsFontForContentSizeCategory = true
            answer.isEditable = false
            answer.isSelectable = true
            answer.dataDetectorTypes = []
            answer.textDragInteraction?.isEnabled = false
            answer.backgroundColor = .secondarySystemBackground
            let answerHeight = answer.heightAnchor.constraint(equalToConstant: 102)
            answerHeight.priority = .defaultHigh
            answerHeight.isActive = true
            answer.delegate = self
            pick.setTitle(input.copy.pick, for: .normal)
            let pickHeight = pick.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            pickHeight.priority = .defaultHigh
            pickHeight.isActive = true
            pick.isEnabled = false
            pick.addAction(UIAction { [weak self] _ in self?.chooseText() }, for: .primaryActionTriggered)
            excerpt.isHidden = true
            excerpt.font = .preferredFont(forTextStyle: .title3)
            excerpt.adjustsFontForContentSizeCategory = true
            excerpt.numberOfLines = 0
            status.font = .preferredFont(forTextStyle: .footnote)
            status.adjustsFontForContentSizeCategory = true
            status.numberOfLines = 3
            status.text = input.copy.instructions
            // Reserve the status and confirm rows from the start so adding a
            // button never shifts the image behind an already-selected region.
            status.heightAnchor.constraint(equalToConstant: max(56, status.font.lineHeight * 3 + 4)).isActive = true
            confirmSeat.heightAnchor.constraint(equalToConstant: 46).isActive = true
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            cancel.setTitle(input.copy.cancel, for: .normal)
            cancel.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                input.host.closePDFReview(input.ticket)
            }, for: .primaryActionTriggered)
            let stack = UIStackView(arrangedSubviews: [heading, answer, pick, excerpt, status,
                                                       surface, confirmSeat, cancel])
            stack.axis = .vertical
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
            let safe = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
                stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12)
            ])
            surface.completed = { [weak self] rect, fit in self?.review(rect, fitted: fit) }
            surface.fitChanged = { [weak self] in
                guard let self, seal != nil, confirm?.isEnabled == true else { return }
                confirm?.isEnabled = false
                status.text = input.copy.unsupported
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !mounted else { return }
            mounted = true
            let editor = input.editor
            guard input.host.bindMountedPDFPreview(input.ticket, editor: editor, child: self,
                                                   erase: { [weak self] in self?.eraseSensitiveContent() }),
                  permitsDisplay()
            else { refuseMounted(); return }
            guard editor.pdfAnnotationCanvasIsIdle, editor.status == .saved,
                  view.bounds.width >= 390, view.bounds.height >= 420,
                  !UIAccessibility.isVoiceOverRunning,
                  TutorNativePDFPlacementPreview.canDisplayAnswer(input.acceptedAnswer)
            else {
                status.text = UIAccessibility.isVoiceOverRunning ? input.copy.visualOnly : input.copy.unsupported
                return
            }
            let before = editor.scene
            let beforeRevision = editor.contentRevision
            do {
                let actual = try TutorNativePDFPlacementRenderer.page(source: input.source, leaf: input.leaf,
                                                                      board: before, viewport: editor.visible)
                TutorPlacementUIKitHost.publishMountedPDFPreview(actual, current: {
                    self.permitsDisplay() && editor.pdfAnnotationCanvasIsIdle &&
                        editor.blocks == before.blocks && editor.pages == before.pages &&
                        editor.canvas.zoomScale == before.zoom && editor.contentRevision == beforeRevision &&
                        editor.savedContentRevision == beforeRevision && editor.visible == actual.viewport &&
                        !editor.hasUnreportedInk && !editor.inkBusy &&
                        editor.drawing.strokes.count == before.drawing.strokes.count &&
                        BoardStore.hasPrefix(editor.drawing.strokes, before.drawing)
                }, install: { page in
                    self.page = page
                    snapshot = before
                    revision = beforeRevision
                    let pageTitle = String(localized: "第 \(input.leaf + 1) 页")
                    heading.text = TutorSources.displayName(page.source) + " · " + pageTitle
                    answer.text = input.acceptedAnswer
                    let caret = NSRange(location: 0, length: 0)
                    if #available(iOS 26.0, *) { answer.selectedRanges = [caret] }
                    else { answer.selectedRange = caret }
                    pick.isEnabled = false
                    surface.show(page.baseline)
                }, erase: { self.refuseMounted() })
            } catch {
                guard permitsDisplay() else { refuseMounted(); return }
                status.text = input.copy.unsupported
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard textView === answer, picked == nil else { return }
            let ranges = TutorNativePDFPlacementPreview.answerSelectionRanges(in: textView)
            pick.isEnabled = page != nil && currentChoice(from: ranges) != nil
            if page != nil {
                status.text = ranges.contains(where: { $0.length > 0 }) && !pick.isEnabled
                    ? input.copy.invalidText : input.copy.instructions
            }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            // Position selection is local and has its own explicit action.
            UIMenu(children: [])
        }

        private func currentChoice(from ranges: [NSRange]) -> String? {
            TutorNativePDFPlacementPreview.explicitlySelectedText(
                in: input.acceptedAnswer, visibleText: answer.text ?? "", ranges: ranges)
        }

        private func chooseText() {
            guard !UIAccessibility.isVoiceOverRunning else { status.text = input.copy.visualOnly; return }
            let ranges = TutorNativePDFPlacementPreview.answerSelectionRanges(in: answer)
            guard let before = snapshot, let revision, picked == nil, let literal = currentChoice(from: ranges)
            else { return }
            TutorPlacementUIKitHost.publishMountedPDFPreview(literal, current: {
                self.permitsDisplay() && self.stillCurrent(before, revision: revision)
            }, install: { value in
                // Show the verbatim selection above the actual original page. The
                // user sees this same literal before choosing where to put it.
                picked = value
                answer.resignFirstResponder()
                answer.isHidden = true
                pick.isHidden = true
                excerpt.text = value
                excerpt.isHidden = false
                surface.canSelect = true
                status.text = input.copy.chooseArea
            }, erase: { self.refuseMounted() })
        }

        private func review(_ rect: CGRect, fitted: CGRect) {
            guard seal == nil, let picked, let page, let before = snapshot, let revision else { return }
            let selected = Data(picked.utf8)
            guard permitsDisplay(), showsPicked(selected), stillCurrent(before, revision: revision)
            else { refuseMounted(); return }
            guard !UIAccessibility.isVoiceOverRunning else { status.text = input.copy.visualOnly; return }
            do {
                let region = try TutorNativePDFPlacementRenderer.displaySelection(rect, fitted: fitted, on: page)
                let generated = try TutorNativePDFPlacementRenderer.mark(picked, in: region, on: page)
                guard TutorPlacementUIKitHost.publishMountedPDFPreview(generated, current: {
                    self.permitsDisplay() && self.showsPicked(generated.answerUTF8) &&
                        self.stillCurrent(before, revision: revision)
                }, install: { mark in
                    result = mark
                    surface.show(mark.raster, outline: rect)
                    surface.layoutIfNeeded()
                }, erase: { self.refuseMounted() })
                else { return }
                guard let shown = surface.shown, shown.raster === generated.raster, shown.fit == fitted
                else { throw TutorNativePDFPlacementRenderer.Refusal.selection }
                let displayed = TutorPlacementUIKitHost.PDFDisplayedSelection(
                    layout: shown.epoch, raster: ObjectIdentifier(generated.raster), fittedPage: fitted,
                    selectedInSurface: rect, selectedWorld: generated.regionInWorld, visibleAnswerUTF8: generated.answerUTF8)
                seal = displayed
                surface.canSelect = false
                let editor = input.editor
                let site = CanvasPDFAnnotationAttempt.Site(
                    editor: ObjectIdentifier(editor), notebook: input.ticket.owner.book,
                    checkpointURL: editor.store.url.standardizedFileURL, source: input.source, leaf: input.leaf,
                    revision: revision, viewport: page.viewport, zoom: before.zoom, beforeInk: before.drawing,
                    selectedWorld: generated.regionInWorld)
                guard let button = input.host.holdPDFReview(
                    input.ticket, site: site, before: before.blocks, displayInk: generated.displayInk,
                    displayed: displayed, confirmTitle: input.copy.save,
                    currentVerifiedSelection: { [weak self] in self?.currentSeal() },
                    finished: { [weak self] outcome in self?.didFinish(outcome) }
                ), permitsDisplay(), showsPicked(generated.answerUTF8)
                else { refuseMounted(); return }
                button.translatesAutoresizingMaskIntoConstraints = false
                confirmSeat.addSubview(button)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: confirmSeat.leadingAnchor),
                    button.trailingAnchor.constraint(equalTo: confirmSeat.trailingAnchor),
                    button.topAnchor.constraint(equalTo: confirmSeat.topAnchor),
                    button.bottomAnchor.constraint(equalTo: confirmSeat.bottomAnchor)
                ])
                confirm = button
                status.text = input.copy.selected
            } catch {
                TutorPlacementUIKitHost.publishMountedPDFPreview(page.baseline, current: {
                    self.permitsDisplay() && self.showsPicked(selected) && self.stillCurrent(before, revision: revision)
                }, install: { raster in
                    result = nil
                    seal = nil
                    surface.show(raster)
                    status.text = (error as? TutorNativePDFPlacementRenderer.Refusal) == .glyph
                        ? input.copy.unsupported : input.copy.clipped
                }, erase: { self.refuseMounted() })
            }
        }

        private func permitsDisplay() -> Bool {
            // Revalidate the accepted row before rechecking the mounted gate.
            input.stillShowsAcceptedAnswer() &&
                input.host.permitsMountedPDFPreview(input.ticket, editor: input.editor, child: self)
        }

        private func showsPicked(_ text: Data) -> Bool {
            guard let picked, let visible = excerpt.text, !excerpt.isHidden else { return false }
            return Data(picked.utf8) == text && Data(visible.utf8) == text
        }

        private func eraseSensitiveContent() {
            heading.text = nil
            page = nil
            picked = nil
            answer.resignFirstResponder()
            answer.text = nil
            pick.isEnabled = false
            excerpt.text = nil
            confirm?.isEnabled = false
            surface.clear()
            seal = nil
            result = nil
            snapshot = nil
            revision = nil
        }

        private func refuseMounted() {
            eraseSensitiveContent()
            status.text = input.copy.unsupported
            input.host.closePDFReview(input.ticket)
        }

        private func didFinish(_ outcome: TutorPlacementUIKitHost.PDFWriteOutcome) {
            switch outcome {
            case .committed: status.text = input.copy.saved
            case .rejected(.commitUnconfirmed): status.text = input.copy.unknown
            case .rejected: status.text = input.copy.unsupported
            }
            cancel.setTitle(input.copy.close, for: .normal)
        }

        private func stillCurrent(_ before: Board, revision: Int) -> Bool {
            let editor = input.editor
            guard let page else { return false }
            return editor.pdfAnnotationCanvasIsIdle && editor.status == .saved && editor.contentRevision == revision &&
                editor.savedContentRevision == revision && editor.blocks == before.blocks &&
                editor.pages == before.pages && !editor.hasUnreportedInk && !editor.inkBusy &&
                editor.canvas.zoomScale == before.zoom && editor.visible == page.viewport &&
                editor.drawing.strokes.count == before.drawing.strokes.count &&
                BoardStore.hasPrefix(editor.drawing.strokes, before.drawing)
        }

        private func currentSeal() -> TutorPlacementUIKitHost.PDFDisplayedSelection? {
            guard let result, let seal, let before = snapshot, let revision, let shown = surface.shown,
                  shown.raster === result.raster, shown.epoch == seal.layout, shown.fit == seal.fittedPage,
                  surface.outline == seal.selectedInSurface, !UIAccessibility.isVoiceOverRunning,
                  permitsDisplay(), showsPicked(result.answerUTF8), stillCurrent(before, revision: revision)
            else { return nil }
            return seal
        }
    }
}

@MainActor
private final class TutorNativePDFSelectionSurface: UIView {
    struct Shown {
        let raster: UIImage // Held strongly until this actual surface is replaced.
        let fit: CGRect
        let epoch: UUID
    }
    private let image = UIImageView()
    private let border = CAShapeLayer()
    private var epoch = UUID()
    private var fitted = CGRect.zero
    private var start: (CGPoint, UUID)?
    private(set) var outline: CGRect?
    var canSelect = false
    var completed: ((CGRect, CGRect) -> Void)?
    var fitChanged: (() -> Void)?

    func clear() {
        canSelect = false
        epoch = UUID()
        start = nil
        image.image = nil
        paint(nil)
    }

    var shown: Shown? {
        guard let raster = image.image, window != nil, TutorNativePDFPlacementRenderer.finite(fitted) else { return nil }
        return Shown(raster: raster, fit: fitted, epoch: epoch)
    }

    init() {
        super.init(frame: .zero)
        addSubview(image)
        border.strokeColor = UIColor.systemBlue.cgColor
        border.fillColor = UIColor.clear.cgColor
        border.lineWidth = 2
        layer.addSublayer(border)
        let drag = UIPanGestureRecognizer(target: self, action: #selector(handlePDFRegionPan(_:)))
        drag.maximumNumberOfTouches = 1
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                  NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        addGestureRecognizer(drag)
    }
    required init?(coder: NSCoder) { return nil }

    func show(_ raster: UIImage, outline: CGRect? = nil) {
        epoch = UUID()
        start = nil
        image.image = raster
        paint(outline)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        border.frame = bounds
        guard let raster = image.image else { return }
        let size = Documents.fit(raster.size, in: bounds.size)
        let next = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        let changed = next != fitted
        if changed {
            fitted = next
            epoch = UUID()
            start = nil
            paint(nil)
        }
        image.frame = fitted
        if changed { fitChanged?() }
    }

    private func paint(_ rect: CGRect?) {
        outline = rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        border.path = rect.map { UIBezierPath(rect: $0).cgPath }
        CATransaction.commit()
    }

    @objc private func handlePDFRegionPan(_ gesture: UIPanGestureRecognizer) {
        guard canSelect, let shot = shown else { return }
        let point = gesture.location(in: self)
        if gesture.state == .began {
            let offset = gesture.translation(in: self)
            let first = CGPoint(x: point.x - offset.x, y: point.y - offset.y)
            start = shot.fit.contains(first) ? (first, shot.epoch) : nil
            return
        }
        guard let (first, pending) = start, pending == shot.epoch else { return }
        let rect = CGRect(x: min(first.x, point.x), y: min(first.y, point.y),
                          width: abs(point.x - first.x), height: abs(point.y - first.y))
        switch gesture.state {
        case .changed: paint(shot.fit.contains(rect) ? rect : nil)
        case .ended:
            start = nil
            guard min(rect.width, rect.height) >= 8, shot.fit.contains(rect) else { paint(nil); return }
            paint(rect)
            completed?(rect, shot.fit)
        default: start = nil; paint(nil)
        }
    }
}

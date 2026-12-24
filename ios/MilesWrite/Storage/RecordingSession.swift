import SwiftUI
import Combine
import Observation
import AVFoundation
import CryptoKit
import PencilKit

/// Only index the recorded groups on the current revision. Several surviving
/// pieces of an erased stroke can share an anchor.
struct RecordingInkMap {
    private var positions = [String: CGRect]()
    private var hits = [(key: String, rect: CGRect)]()
    private var grid = InkGrid()
    private var events = [(time: Double, key: String)]()

    init(_ strokes: [PKStroke], times: [String: Double]) {
        guard !times.isEmpty else { return }
        for stroke in strokes {
            let key = stroke.groupKey
            guard let time = times[key], time.isFinite else { continue }
            let rect = stroke.renderBounds
            if positions[key] == nil { events.append((time, key)) }
            positions[key] = positions[key]?.union(rect) ?? rect
            grid.insert(rect)
            hits.append((key, rect))
        }
        events.sort { ($0.time, $0.key) < ($1.time, $1.key) }
    }

    func latest(at time: Double) -> (String, CGRect)? {
        let i = upperBound(time)
        guard i > 0, time - events[i - 1].time < 0.5,
              let rect = positions[events[i - 1].key] else { return nil }
        return (events[i - 1].key, rect)
    }
    private func upperBound(_ time: Double) -> Int {
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
    func nearest(to time: Double) -> CGRect? {
        let i = upperBound(time)
        guard let best = [i-1, i].filter({ events.indices.contains($0) })
            .min(by: { abs(events[$0].time - time) < abs(events[$1].time - time) }),
              abs(events[best].time - time) < 12 else { return nil }
        return positions[events[best].key]
    }
    func key(at point: CGPoint, margin: CGFloat) -> String? {
        let query = CGRect(origin: point, size: .zero).insetBy(dx: -margin, dy: -margin)
        for i in grid.visible(query).reversed() where hits[i].rect.insetBy(dx: -margin, dy: -margin).contains(point) {
            return hits[i].key
        }
        return nil
    }
}

/// A callback carries only the immutable ticket. The session owns and checks
/// the corresponding slot on MainActor, even after a framework call suspends.
struct RecordingWorkSlot: Sendable {
    private var current: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        current = id
        return id
    }

    func owns(_ id: UUID) -> Bool { current == id }

    @discardableResult
    mutating func finish(_ id: UUID) -> Bool {
        guard owns(id) else { return false }
        invalidate()
        return true
    }

    mutating func invalidate() { current = nil }
}

/// Foundation permits synchronous observer removal from any thread. The
/// opaque token is never exposed or examined; its sole owner removes it once.
private final class RecordingInterruptionObservation: @unchecked Sendable {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    init(center: NotificationCenter = .default, name: Notification.Name,
         receive: @escaping @Sendable (Notification) -> Void) {
        self.center = center
        token = center.addObserver(forName: name, object: nil, queue: .main, using: receive)
    }

    deinit { center.removeObserver(token) }
}

/// Keep every reported audio time for bookmarks and ink. Only views that render the
/// playhead or waveform subscribe to its display cadence.
@MainActor @Observable
final class RecordingClock {
    @ObservationIgnored private(set) var precise = 0.0
    private var displayRevision = 0

    var displayed: Double {
        _ = displayRevision
        return precise
    }

    func update(_ seconds: Double, capturing: Bool) {
        let refresh = !capturing || Int(seconds * 5) != Int(precise * 5)
        precise = seconds
        if refresh { displayRevision &+= 1 }
    }
}

struct QuestionPlaybackScope: Equatable {
    let book: UUID
    let directory: URL
    let workspace: String
    let generation: UInt64
    let canvas: String
    let editor: UUID
}

/// Freeze the exact ink region plus document identity, not just its visible coordinates.
/// Data has value semantics and is not read or hashed again when the offer is created.
struct QuestionPlaybackAnchor: Equatable {
    let block: String?
    let page: Int?
    let local: CGRect
    let world: CGRect
    private let pdf: Data?

    init?(target: Destination, source: BoardBlock?) {
        guard let local = target.bounds, Self.valid(local),
              target.block == source?.id else { return nil }
        self.block = target.block
        self.page = target.page
        self.local = local
        if target.pageCoordinates {
            guard let source, source.kind == .pdf, let data = source.data, let page = target.page,
                  source.page == page, let world = Documents.annotationBounds(local, page: page, in: source),
                  Self.valid(world) else { return nil }
            self.world = world
            self.pdf = data
        } else {
            if let page = target.page {
                guard let source, source.page == page, (0..<Documents.pageCount(source)).contains(page) else { return nil }
            }
            self.world = local
            self.pdf = nil
        }
    }

    func stillMatches(in blocks: [BoardBlock]) -> Bool {
        guard let block else { return page == nil && pdf == nil }
        guard let source = blocks.first(where: { $0.id == block }) else { return false }
        if let pdf {
            guard let page, source.kind == .pdf, source.page == page,
                  source.data == pdf else { return false }
            return Documents.annotationBounds(local, page: page, in: source) == world
        }
        if let page { return source.page == page && (0..<Documents.pageCount(source)).contains(page) }
        return true
    }

    private static func valid(_ rect: CGRect) -> Bool {
        !rect.isEmpty && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite &&
            rect.maxX.isFinite && rect.maxY.isFinite
    }
}

/// Only a loaded ordinary editor can prove its own save did not change
/// the requested source. A cold destination uses its pinned file revision.
enum QuestionPlaybackLiveSource: Equatable {
    case ink(CGRect, Set<String>)
    case pdf(id: String, page: Int, bytes: Data)

    @MainActor
    static func capture(_ target: Destination, board: CanvasController) -> Self? {
        if target.pageCoordinates {
            guard let source = board.allBlocks.first(where: { $0.id == target.block }),
                  source.kind == .pdf, let page = target.page, (0..<Documents.pageCount(source)).contains(page),
                  let bytes = source.data else { return nil }
            return .pdf(id: source.id, page: page, bytes: bytes)
        }
        guard let bounds = target.bounds, !bounds.isEmpty, !bounds.isInfinite,
              bounds.minX.isFinite, bounds.minY.isFinite, bounds.maxX.isFinite, bounds.maxY.isFinite
        else { return nil }
        // Focus retains world positions but temporarily hides other strokes.
        // The existing scene merges them in the same coordinates as exitFocus.
        let strokes = board.isFocused ? board.scene.drawing.strokes : board.drawing.strokes
        return .ink(bounds, Set(strokes.lazy.filter { bounds.intersects($0.renderBounds) }.map(\.groupKey)))
    }

    @MainActor
    func matches(_ target: Destination, board: CanvasController) -> Bool {
        Self.capture(target, board: board) == self
    }

    @MainActor
    static func inkKeys(in bounds: CGRect, board: CanvasController) -> Set<String> {
        Set(board.drawing.strokes.lazy.filter { bounds.intersects($0.renderBounds) }.map(\.groupKey))
    }
}

struct QuestionPlaybackOffer: Identifiable, Equatable {
    struct Candidate: Identifiable, Equatable {
        fileprivate struct Segment: Equatable {
            let clip: String
            let offset: Double
            let duration: Double
        }

        let id: String
        let ordinal: Int
        let title: String
        let frame: CGRect
        let anchorTime: Double
        let playTime: Double
        fileprivate let key: String
        fileprivate let anchorSegment: Segment
        fileprivate let playSegment: Segment
    }

    let id = UUID()
    let scope: QuestionPlaybackScope
    let anchor: QuestionPlaybackAnchor
    let options: [Candidate]

    static func candidates(in blocks: [BoardBlock], keys: Set<String>, only wanted: String? = nil) -> [Candidate] {
        guard !keys.isEmpty else { return [] }
        var ordinal = 0
        return blocks.compactMap { item in
            guard item.kind == .recording, let note = item.recording else { return nil }
            ordinal += 1
            guard wanted == nil || item.id == wanted, !note.ink.isEmpty else { return nil }
            let duration = note.duration
            guard duration.isFinite, duration > 0,
                  let match = keys.lazy.compactMap({ key -> (String, Double)? in
                      guard let time = note.ink[key], time.isFinite, (0...duration).contains(time) else { return nil }
                      return (key, time)
                  }).min(by: { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }) else { return nil }
            let start = max(0, match.1 - 3)
            guard let anchor = segment(at: match.1, in: note), let play = segment(at: start, in: note) else { return nil }
            return Candidate(id: item.id, ordinal: ordinal, title: item.title, frame: item.frame, anchorTime: match.1,
                             playTime: start, key: match.0, anchorSegment: anchor, playSegment: play)
        }
    }

    private static func segment(at time: Double, in note: Recording) -> Candidate.Segment? {
        var start = 0.0
        for (index, clip) in note.clips.enumerated() {
            let end = start + clip.duration
            if time < end || (index == note.clips.count - 1 && time == end) {
                return .init(clip: clip.digest, offset: start, duration: clip.duration)
            }
            start = end
        }
        return nil
    }

    func authenticates(_ selected: Candidate, in live: [Candidate], scope current: QuestionPlaybackScope) -> Bool {
        scope == current && options.contains(selected) && live.contains(selected)
    }
}

@MainActor
final class RecordingSession: ObservableObject {
    weak var board: CanvasController?
    @Published var itemID: String?
    @Published var capturing = false {
        didSet { if !capturing { LocalWorkScheduler.shared.loadChanged() } }
    }
    @Published var paused = false
    @Published var interruptedTake: String?
    @Published var playing = false
    private let clock = RecordingClock()
    private(set) var elapsed: Double {
        get { clock.precise }
        set { clock.update(newValue, capturing: capturing) }
    }
    var displayElapsed: Double { clock.displayed }
    private var peaks = [UInt8]()
    var livePeaks: [UInt8] { Array(peaks.suffix(240)) }
    @Published var marks = [Double]()
    @Published var rate: Float = 1
    @Published var caption = ""
    @Published var busy = ""
    @Published var error = ""

    /// A stopped take that was not written into the notebook. The draft stays
    /// on disk and the departure flow must offer a stay/leave choice instead of
    /// silently moving to another notebook, where the old error would vanish.
    struct CommitFailure: Equatable {
        let take: String
        let book: UUID?
        let message: String
        let keptDraft: Bool
        let awaitingBlockID: String?
    }
    @Published private(set) var commitFailure: CommitFailure?
    private var bookID: UUID?
    @Published var expanded = false
    @Published var tab = 0
    @Published var settings = false
    @Published var preparing = false
    @Published var followInk = true
    @Published var skipSilence = false
    @Published var progress: Double?
    @Published var installed = XASR.installed
    private var speechWork = RecordingWorkSlot()
    private var speech: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var download: Task<Void, Never>?
    private var audio: AudioCapture?
    private var player: AVAudioPlayer?
    private var clipIndex = 0
    private var clipBase = 0.0
    private var ink = [String: Double]()
    private var startPoint = CGPoint.zero
    private var placement: CGRect?
    private var angle: CGFloat = 0
    private var microphoneRequest = RecordingWorkSlot()
    private var targetID = ""
    private var appendID: String?
    private var appendSource: AppendSource?
    private var previousBookmarks = 0
    private var durationBefore = 0.0
    private var captureStarted = Date.distantFuture
    private var previousPartial = false
    private var lastInk: String?
    private var index: RecordingInkMap?
    func invalidateInk() { index = nil; lastInk = nil }
    private func inkMap(_ board: CanvasController, _ note: Recording) -> RecordingInkMap {
        if let index { return index }
        let map = RecordingInkMap(board.drawing.strokes, times: note.ink)
        index = map
        return map
    }

    @Published private(set) var questionPlaybackOffer: QuestionPlaybackOffer?

    func cancelQuestionPlayback(nonce: UUID? = nil) {
        guard let offer = questionPlaybackOffer, nonce == nil || offer.id == nonce else { return }
        questionPlaybackOffer = nil
    }

    private func questionInkKeys(_ anchor: QuestionPlaybackAnchor, board: CanvasController) -> Set<String> {
        QuestionPlaybackLiveSource.inkKeys(in: anchor.world, board: board)
    }

    /// A question tap already authorizes the sole match. Multiple matches
    /// never start a player until an exact offered item is chosen.
    func reviewInk(at anchor: QuestionPlaybackAnchor, scope: QuestionPlaybackScope) -> Bool {
        cancelQuestionPlayback()
        guard let board, board.ready, !locked, anchor.stillMatches(in: board.blocks),
              board.blocks.contains(where: { $0.recording?.ink.isEmpty == false }) else { return false }
        let options = QuestionPlaybackOffer.candidates(in: board.blocks, keys: questionInkKeys(anchor, board: board))
        guard let first = options.first else { return false }
        if options.count == 1 { return startQuestionPlayback(first) }
        questionPlaybackOffer = .init(scope: scope, anchor: anchor, options: options)
        return true
    }

    func chooseQuestionPlayback(nonce: UUID, option: QuestionPlaybackOffer.Candidate,
                                scope: QuestionPlaybackScope) -> Bool {
        guard let offer = questionPlaybackOffer, offer.id == nonce else { return false }
        cancelQuestionPlayback()
        guard let board, board.ready, !locked, offer.scope == scope,
              offer.anchor.stillMatches(in: board.blocks) else { return false }
        let live = QuestionPlaybackOffer.candidates(in: board.blocks, keys: questionInkKeys(offer.anchor, board: board), only: option.id)
        guard offer.authenticates(option, in: live, scope: scope) else { return false }
        return startQuestionPlayback(option)
    }

    private func startQuestionPlayback(_ option: QuestionPlaybackOffer.Candidate) -> Bool {
        guard !locked, let item = board?.blocks.first(where: { $0.id == option.id }),
              selectForReview(item) else { return false }
        // The old player cache does not identify a replacement clip at the
        // same index. Only after this exact option wins, discard that cache.
        pause()
        player = nil
        followInk = true
        seek(option.playTime, start: true)
        return true
    }
    private var anchor: URL?
    private var draftFiles: AudioCapture.DraftFiles?
    private var manifestVersion: BoardFileVersion.File?
    private var transcriptionURL: URL?
    private struct PendingTranscription: Codable {
        let id: String
        let take: String
        let firstClip: Int
        let previousPartial: Bool
    }
    private var interruption: RecordingInterruptionObservation?
    private var interruptionWork = RecordingWorkSlot()
    var item: BoardBlock? { board?.blocks.first { $0.id == itemID } }
    var note: Recording? { item?.recording }
    func isCapturing(_ id: String) -> Bool { capturing && id == (appendID ?? targetID) }

    // An exposed accessibility/menu action can run after an interruption or a
    // different take has started. It must never mark a saved item or flip a
    // newly resumed recorder because a stale menu still says "Resume".
    enum ActiveCommand { case pause, resume, mark, finish }
    var activeTakeForControls: String? { capturing && !targetID.isEmpty ? targetID : nil }

    static func accepts(_ command: ActiveCommand, for expected: String, active: String?, paused: Bool) -> Bool {
        guard !expected.isEmpty, active == expected else { return false }
        switch command {
        case .pause: return !paused
        case .resume: return paused
        case .mark, .finish: return true
        }
    }

    func perform(_ command: ActiveCommand, for take: String) {
        guard Self.accepts(command, for: take, active: activeTakeForControls, paused: paused) else { return }
        switch command {
        case .pause, .resume: togglePause()
        case .mark: mark()
        case .finish: finish()
        }
    }

    func savePlacement(_ block: BoardBlock) {
        guard isCapturing(block.id) else { return }
        placement = block.frame
        angle = block.rotation
        try? checkpoint()
    }

    func locateRecording() {
        guard let board, let block = board.recordingDraft ?? board.blocks.first(where: { isCapturing($0.id) }) else { return }
        board.go(to: CGPoint(x: block.frame.midX, y: block.frame.midY))
    }
    @Published var dictating = false
    var locked: Bool { Self.isLocked(dictating: dictating, capturing: capturing, preparing: preparing, busy: busy) }

    // Publish only changes to the actual lock. The recording clock, caption
    // updates, and repeated work labels must not invalidate canvas menus.
    var lockChanges: AnyPublisher<Bool, Never> {
        $dictating.combineLatest($capturing, $preparing, $busy)
            .map { state in
                Self.isLocked(dictating: state.0, capturing: state.1, preparing: state.2, busy: state.3)
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    private nonisolated static func isLocked(dictating: Bool, capturing: Bool, preparing: Bool, busy: String) -> Bool {
        dictating || capturing || preparing || !busy.isEmpty
    }
    var live: Bool { UserDefaults.standard.bool(forKey: "recording.live") }
    var language: Locale { Locale(identifier: UserDefaults.standard.string(forKey: "recording.language") ?? "zh-CN") }

    func connect(_ owner: CanvasController, store: BoardStore) {
        board = owner
        bookID = store.bookID
        LocalWorkScheduler.shared.register(self)
        anchor = store.url.appendingPathExtension("voice")
        transcriptionURL = store.url.appendingPathExtension("audio").appending(path: "transcription.plist")
        let ticket = interruptionWork.begin()
        interruption = RecordingInterruptionObservation(name: AVAudioSession.interruptionNotification) { [weak self] event in
            guard (event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.interruptionWork.owns(ticket) else { return }
                self.interrupt()
            }
        }
    }

    deinit {
        interruption = nil
        timer?.cancel(); speech?.cancel(); download?.cancel()
        audio?.stop()
    }

    func install() {
        guard download == nil, !locked else { return }
        error = ""
        progress = 0
        download = Task { [weak self] in
            defer { self?.installed = XASR.installed; self?.progress = nil; self?.download = nil }
            do {
                try await XASR.install { [weak self] p in
                    Task { @MainActor in if self?.progress != nil { self?.progress = p } }
                }
            } catch { if !Task.isCancelled { self?.error = error.localizedDescription } }
        }
    }
    func cancelDownload() { download?.cancel() }
    func removeModel() {
        guard !locked, download == nil else { return }
        do { try FileManager.default.removeItem(at: XASR.folder); installed = false }
        catch { self.error = error.localizedDescription }
    }

    // A block ID survives replacement and sync. Bind new append drafts to the
    // ordered audio timeline, without persisting audio or rehashing it at each
    // checkpoint. Editing marks or fixing a transcript can still unblock retry.
    struct AppendSource: Codable, Equatable {
        let take: String?
        let timeline: Data

        init(_ recording: Recording) {
            take = recording.take
            timeline = Self.fingerprint(recording.clips[...])
        }

        static func fingerprint(_ clips: ArraySlice<Recording.Clip>) -> Data {
            var hash = SHA256()
            for clip in clips {
                // Fixed-width digest followed by the exact playback duration.
                hash.update(data: Data(clip.digest.utf8))
                withUnsafeBytes(of: clip.duration.bitPattern.bigEndian) { hash.update(bufferPointer: $0) }
            }
            return Data(hash.finalize())
        }
    }

    // Only committed clips and the small timing manifest survive a crash.
    struct Draft: Codable {
        var id: String
        var append: String?
        var point: CGPoint
        var ink: [String: Double]
        var marks: [Double]
        var peaks: [UInt8]
        var placement: CGRect?
        var angle: CGFloat?
        var source: AppendSource? = nil
    }

    func claimDraft(continuing recording: Recording? = nil) throws -> AudioCapture.DraftFiles {
        guard let anchor, !capturing, draftFiles == nil else { throw CocoaError(.fileWriteNoPermission) }
        let files = try AudioCapture.createDraft(at: anchor)
        draftFiles = files
        appendSource = recording.map(AppendSource.init)
        previousBookmarks = recording?.marks.count ?? 0
        targetID = UUID().uuidString
        manifestVersion = nil
        return files
    }

    private func checkedManifest() throws -> URL {
        guard let draftFiles, draftFiles.directory == anchor else { throw CocoaError(.fileWriteNoPermission) }
        try draftFiles.check()
        let url = draftFiles.directory.appending(path: "draft.plist")
        guard try BoardFileVersion.File.optional(url) == manifestVersion else { throw draftFiles.collision() }
        return url
    }

    private func checkpoint() throws {
        let draft = Draft(id: targetID, append: appendID, point: startPoint, ink: ink, marks: marks, peaks: peaks,
                          placement: placement, angle: angle, source: appendSource)
        let bytes = try PropertyListEncoder().encode(draft)
        let url = try checkedManifest()
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        manifestVersion = try BoardFileVersion.File(url)
    }

    // Keep only a local pointer alongside the audio. Do not copy unfinished
    // tasks into portable board files or register them in the undo history.
    private func resumeTranscription() {
        guard !locked, let board, let url = transcriptionURL,
              let bytes = try? Data(contentsOf: url),
              let job = try? PropertyListDecoder().decode(PendingTranscription.self, from: bytes) else { return }
        guard let block = board.blocks.first(where: { $0.id == job.id }),
              let recording = block.recording, recording.take == job.take,
              recording.clips.indices.contains(job.firstClip) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let offset = recording.clips.prefix(job.firstClip).reduce(0.0) { $0 + $1.duration }
        open(block, at: offset)
        previousPartial = job.previousPartial
        recognize(.files(Array(recording.clips.dropFirst(job.firstClip))), appendOffset: offset)
    }

    var pendingDraftFailure: CommitFailure? {
        guard let failure = commitFailure, failure.keptDraft else { return nil }
        return failure
    }

    func clearCommitFailure(_ take: String) {
        if commitFailure?.take == take { commitFailure = nil }
    }

    func reconcileCommitFailure() {
        guard let failure = commitFailure, let id = failure.awaitingBlockID, failure.book == bookID,
              !capturing, let board, board.status == .saved,
              board.allBlocks.contains(where: { $0.id == id && $0.recording?.take == failure.take }) else { return }
        // The editor only acknowledges this take. Recovery owns cleanup after
        // reading the manifest, which may now belong to a different recording.
        clearCommitFailure(failure.take)
        if error == failure.message { error = "" }
    }

    private func failCommit(_ message: String, keptDraft: Bool, take: String? = nil,
                            awaitingBlockID: String? = nil, rawAudio: Bool = false) {
        let id = take ?? targetID
        guard !id.isEmpty else { return }
        let detail = awaitingBlockID != nil || !keptDraft || rawAudio ? message :
            message + " " + String(localized: "重新打开这本笔记，或点「开始录音」尝试恢复草稿。", table: "Recording")
        commitFailure = CommitFailure(take: id, book: bookID, message: detail, keptDraft: keptDraft,
                                      awaitingBlockID: awaitingBlockID)
    }

    private func draftFolderExists() -> Bool {
        guard let anchor else { return false }
        return FileManager.default.fileExists(atPath: anchor.path)
    }

    func recover() {
        guard let board, board.ready, let anchor, !locked else { return }
        var recoveryFiles: AudioCapture.DraftFiles?
        defer { if recoveryFiles?.conflicted != true { resumeTranscription() } }
        guard FileManager.default.fileExists(atPath: anchor.path) else { return }
        var recoveryTake: String?
        do {
            let files = try AudioCapture.DraftFiles(anchor)
            recoveryFiles = files
            let segments = try files.checkSegments(recovery: true)
            let manifest = anchor.appending(path: "draft.plist")
            let data: Data
            let version: BoardFileVersion.File
            do {
                try files.regularFile(manifest)
                version = try BoardFileVersion.File(manifest)
                data = try Data(contentsOf: manifest)
            } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
                // The app may have stopped between claiming the folder and
                // writing its first checkpoint. Leave other I/O errors retryable.
                throw files.collision()
            }
            guard try BoardFileVersion.File.optional(manifest) == version,
                  let draft = try? PropertyListDecoder().decode(Draft.self, from: data),
                  !draft.id.isEmpty, draft.append?.isEmpty != true,
                  draft.source == nil || draft.append != nil else { throw files.collision() }
            recoveryTake = draft.id
            targetID = draft.id; startPoint = draft.point; appendID = draft.append
            appendSource = draft.source
            placement = draft.placement; angle = draft.angle ?? 0
            ink = draft.ink; marks = draft.marks; peaks = draft.peaks
            _ = try commit(files: files, segments: segments, recovering: version)
        } catch {
            let isolated = recoveryFiles.flatMap { Self.isolateConflict($0) }
            let message = isolated ?? String(localized: "录音草稿恢复失败，文件已保留。 ") + RecordingFailure.message(error)
            self.error = message
            if let recoveryTake {
                failCommit(message, keptDraft: isolated != nil || draftFolderExists(), take: recoveryTake,
                           rawAudio: isolated != nil)
            }
        }
    }

    func begin(append: Bool = false) {
        guard !locked, let board, board.ready, let anchor else { return }
        if append, let data = note, data.duration >= 86398 {
            error = String(localized: "当前录音已达上限，请开始新录音。")
            return
        }
        if FileManager.default.fileExists(atPath: anchor.path) { recover(); return }
        cancelQuestionPlayback()
        #if DEBUG && targetEnvironment(simulator)
        if let seed = ProcessInfo.processInfo.environment["MW_UI_INTERRUPTED_RECORDING"] {
            guard let fixture = OpeningUITestFixture.active, fixture.holdA,
                  seed == fixture.b.uuidString, fixture.matches(board.store, book: fixture.b) else { return }
            do { try stageCaptureForTesting(bytes: Data("unfinished-aac".utf8)) }
            catch { self.error = "Recording fixture unavailable" }
            return
        }
        #endif
        preparing = true
        let request = microphoneRequest.begin()
        Task { [weak self, weak board] in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard let self, self.microphoneRequest.owns(request) else { return }
            defer {
                if self.microphoneRequest.finish(request) { self.preparing = false }
            }
            guard let board else { return }
            guard granted else { self.error = String(localized: "请在系统设置中允许 Goodnotebility 使用麦克风。"); return }
            if UIApplication.shared.applicationState == .inactive { try? await Task.sleep(for: .milliseconds(350)) }
            guard self.microphoneRequest.owns(request), board.viewIfLoaded?.window != nil, UIApplication.shared.applicationState == .active else { return }
            self.start(append: append, board: board, anchor: anchor)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // A synthetic take uses the same finalizer without a microphone or permission prompt.
    func stageCaptureForTesting(bytes: Data, append: String? = nil) throws {
        guard !locked, let board, board.ready else { throw CocoaError(.fileWriteUnknown) }
        let original = board.allBlocks.first { $0.id == append }?.recording
        let files = try claimDraft(continuing: original)
        defer { if !capturing { draftFiles = nil } }
        close()
        marks = []; ink = [:]; peaks = []; error = ""; commitFailure = nil
        appendID = append
        startPoint = board.boardCenter
        try checkpoint()
        let url = files.directory.appending(path: "00000.m4a")
        try bytes.write(to: url, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        try files.register(url)
        capturing = true
    }
    #endif

    private func start(append: Bool, board: CanvasController, anchor: URL) {
        guard self.board === board, self.anchor == anchor, draftFiles == nil else { return }
        let old = append ? item : nil
        close()
        let capture = AudioCapture(directory: anchor, existing: old?.recording?.duration ?? 0)
        var activated = false
        startPoint = board.boardCenter
        appendID = old?.id
        let width = min(340 / board.canvas.zoomScale, board.visible.width * 0.72)
        placement = CGRect(x: startPoint.x - width / 2, y: startPoint.y - width * 63 / 340,
                           width: width, height: width * 126 / 340)
        angle = 0
        durationBefore = old?.recording?.duration ?? 0
        previousPartial = old?.recording?.partial ?? false
        marks = []; peaks = []; ink = [:]; elapsed = 0; caption = ""; error = ""; commitFailure = nil
        do {
            let files = try claimDraft(continuing: old?.recording)
            let token = targetID
            try checkpoint()
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            activated = true
            capture.onError = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.activeTakeForControls == token else { return }
                    if self.finish() { self.error = message }
                    else { self.error = message + "\n" + self.error }
                }
            }
            capture.meter = { [weak self] seconds, level in
                Task { @MainActor in
                    guard let self, self.capturing, self.targetID == token else { return }
                    if Int(seconds / 10) != Int(self.elapsed / 10) { try? self.checkpoint() }
                    self.elapsed = seconds
                    self.peaks.append(level)
                    if self.durationBefore + seconds >= 86400 { self.finish() }
                }
            }
            if live {
                let (samples, channel) = AsyncThrowingStream<[Float], Error>.makeStream(bufferingPolicy: .bufferingOldest(200))
                capture.speech = channel
                recognize(.microphone(samples), liveID: token)
            }
            audio = capture
            captureStarted = Date()
            try capture.start(draft: files)
            capturing = true; paused = false
            if let old {
                board.go(to: CGPoint(x: old.frame.midX, y: old.frame.midY))
                board.showRecordingDraft(nil)
            } else if let placement {
                board.showRecordingDraft(BoardBlock(id: targetID, kind: .recording, frame: placement))
            }
        } catch {
            capture.stop(); audio = nil; stopTask()
            if activated { deactivate() }
            if let files = draftFiles {
                if (try? checkedManifest()) != nil, (try? files.checkSegments()) != nil,
                   (try? AudioCapture.clips(in: anchor).isEmpty) == true {
                    _ = try? Self.retireDraft(anchor, complete: 0)
                }
                draftFiles = nil
            }
            self.error = RecordingFailure.message(error)
        }
    }

    func cancelPendingStart() {
        microphoneRequest.invalidate()
        preparing = false
    }

    func togglePause() {
        guard let audio else { return }
        do {
            if paused { try AVAudioSession.sharedInstance().setActive(true); try audio.resume(); captureStarted = Date() }
            else { audio.pause(); try? checkpoint() }
            paused.toggle()
            interruptedTake = nil
        } catch { self.error = RecordingFailure.message(error) }
    }

    func interrupt() {
        cancelQuestionPlayback()
        if let take = activeTakeForControls, !paused {
            togglePause()
            if paused { interruptedTake = take }
        }
        pause()
    }

    func wrote(_ stroke: PKStroke) {
        guard capturing, !paused, stroke.path.creationDate >= captureStarted else { return }
        let time = max(0, elapsed - (stroke.path.last?.timeOffset ?? 0))
        if ink[stroke.groupKey] == nil { ink[stroke.groupKey] = time }
    }

    // Navigation must use the outcome of this take, not a stale player error.
    @discardableResult
    func finish() -> Bool {
        guard capturing else { return true }
        let finishedTake = targetID
        defer { draftFiles = nil }
        if let audio {
            audio.stop()
            self.audio = nil
            deactivate()
        }
        capturing = false; paused = false; interruptedTake = nil
        board?.showRecordingDraft(nil)
        do {
            // The queue has drained. Keep ordinary checkpoint failures recoverable,
            // but never rewrite or import a replaced or conflicted draft.
            guard let draftFiles else { throw CocoaError(.fileWriteNoPermission) }
            _ = try checkedManifest()
            let segments = try draftFiles.checkSegments()
            try? checkpoint()
            _ = try checkedManifest()
            let accepted = try commit(files: draftFiles, segments: segments)
            if live && speech != nil && itemID != nil { busy = String(localized: "正在完成转写…") }
            else if itemID == nil { stopTask() }
            return accepted
        } catch {
            stopTask()
            // Only commit can acknowledge a saved take. A copy with the same
            // take is not evidence of a successful write to the intended block.
            // A marked draft stays in place for recovery. If the disk was
            // full, try a same-directory rename before dropping the live proof.
            let isolated = draftFiles.flatMap { Self.isolateConflict($0, onlyIfUnmarked: true) }
            let message = isolated ?? String(localized: "录音未能写入画板，草稿已保留。 ") + RecordingFailure.message(error)
            self.error = message
            failCommit(message, keptDraft: isolated != nil || draftFolderExists(), take: finishedTake,
                       rawAudio: isolated != nil)
            return false
        }
    }

    private static let conflictPrefix = "conflict-"

    private static func isolateConflict(_ files: AudioCapture.DraftFiles, onlyIfUnmarked: Bool = false) -> String? {
        guard files.conflicted, (try? files.checkDirectory()) != nil else { return nil }
        let marker = files.directory.appending(path: AudioCapture.DraftFiles.conflictMarker)
        if onlyIfUnmarked && FileManager.default.fileExists(atPath: marker.path) { return nil }
        guard let isolated = try? quarantineDraft(files.directory, conflict: true) else { return nil }
        if interruptedAudio(in: isolated, conflict: true).isEmpty {
            return String(localized: "没有可恢复的完整音频片段。")
        }
        return unfinishedGuidance
    }

    @discardableResult
    private static func quarantineDraft(_ anchor: URL, conflict: Bool = false) throws -> URL {
        // The rename can succeed even when there was no space to create the marker.
        let suffix = (conflict ? conflictPrefix : "") + UUID().uuidString
        let quarantine = anchor.appendingPathExtension("interrupted-" + suffix)
        try FileManager.default.moveItem(at: anchor, to: quarantine)
        return quarantine
    }

    // A failed finalization must not block another session or discard the last container.
    @discardableResult
    static func retireDraft(_ anchor: URL, complete: Int) throws -> Bool {
        let manager = FileManager.default
        let files = try manager.contentsOfDirectory(at: anchor, includingPropertiesForKeys: nil)
        let unfinished = files.filter { $0.pathExtension == "m4a" }.count > complete
        if unfinished { try quarantineDraft(anchor) }
        else { try manager.removeItem(at: anchor) }
        return unfinished
    }

    private static func interruptedAudio(in directory: URL, conflict: Bool) -> [URL] {
        let manager = FileManager.default
        func matches(_ url: URL, _ type: FileAttributeType) -> Bool {
            guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { return false }
            return attributes[.type] as? FileAttributeType == type
        }
        guard matches(directory, .typeDirectory),
              let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        let audio = files.filter { $0.pathExtension.lowercased() == "m4a" && matches($0, .typeRegular) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // Ordinary interrupted takes already committed their complete prefix.
        // For conflicts (including older marker-only folders), offer every regular clip.
        if conflict ||
            files.contains(where: { $0.lastPathComponent == AudioCapture.DraftFiles.conflictMarker }) { return audio }
        return Array(audio.suffix(1))
    }

    var interruptedFiles: [URL] {
        guard let anchor else { return [] }
        let folder = anchor.deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let prefix = anchor.lastPathComponent + ".interrupted-"
        return entries.flatMap { directory -> [URL] in
            guard directory.lastPathComponent.hasPrefix(prefix) else { return [] }
            var id = directory.lastPathComponent.dropFirst(prefix.count)
            let conflict = id.hasPrefix(Self.conflictPrefix)
            if conflict { id = id.dropFirst(Self.conflictPrefix.count) }
            guard UUID(uuidString: String(id)) != nil else { return [] }
            return Self.interruptedAudio(in: directory, conflict: conflict)
        }
    }

    private static var unfinishedGuidance: String {
        String(localized: "部分录音未完成。原始片段已留在这本笔记中。长按录音按钮，打开「录音设置」中的「中断的原始录音」尝试导出。", table: "Recording")
    }

    private func commit(files: AudioCapture.DraftFiles, segments: [String: BoardFileVersion.File],
                        recovering version: BoardFileVersion.File? = nil) throws -> Bool {
        guard let board, board.ready, let anchor, files.directory == anchor, !targetID.isEmpty
        else { throw CocoaError(.fileWriteUnknown) }
        let recovery = version != nil
        func verifySnapshot() throws {
            // A late append keeps the same inode. Retire only the exact
            // segment versions that were present before reading the audio.
            guard try files.checkSegments() == segments else { throw files.collision() }
            if let version {
                guard try BoardFileVersion.File.optional(anchor.appending(path: "draft.plist")) == version
                else { throw files.collision() }
            } else { _ = try checkedManifest() }
        }
        func readClips() throws -> [Recording.Clip] {
            let clips = try AudioCapture.clips(in: anchor, draft: files)
            try verifySnapshot()
            return clips
        }
        func retire(complete: Int) throws -> Bool {
            try verifySnapshot()
            return try Self.retireDraft(anchor, complete: complete)
        }
        // A save may have succeeded even if another draft appeared while it
        // was being written. Never erase a replacement or retry a saved take.
        func finishSaved(complete: Int, restored: Bool) {
            clearCommitFailure(targetID)
            do {
                if try retire(complete: complete) {
                    error = Self.unfinishedGuidance
                    failCommit(error, keptDraft: true, rawAudio: true)
                } else if restored { error = String(localized: "已恢复上次中断前的完整片段。") }
            } catch {
                self.error = Self.isolateConflict(files, onlyIfUnmarked: true)
                    ?? String(localized: "录音已保存到画板，但临时草稿未能清理。", table: "Recording")
            }
        }
        // Appending changes the take but keeps the block ID. Copying changes
        // the block ID but keeps the take. Check both, including hidden blocks.
        let blocks = board.allBlocks
        let intendedID = appendID ?? targetID
        if let occupied = blocks.first(where: { $0.id == targetID }) {
            guard recovery, occupied.id == intendedID, occupied.recording?.take == targetID
            else { throw files.collision() }
        }
        if let destination = blocks.first(where: { $0.id == intendedID }) {
            guard destination.kind == .recording, let saved = destination.recording else { throw files.collision() }
            if recovery && saved.take == targetID {
                guard board.status == .saved else {
                    error = String(localized: "请先保存画板，再开始录音。")
                    return false
                }
                let clips = try readClips()
                guard saved.clips.suffix(clips.count).map(\.digest) == clips.map(\.digest)
                else { throw files.collision() }
                // After a successful append the saved take is the new one,
                // but the prefix must still belong to the original timeline.
                if let appendSource {
                    guard appendSource.timeline == AppendSource.fingerprint(saved.clips.dropLast(clips.count))
                    else { throw files.collision() }
                }
                finishSaved(complete: clips.count, restored: false)
                return commitFailure?.take != targetID
            }
            if let appendSource, appendSource != AppendSource(saved) { throw files.collision() }
        } else if appendSource != nil {
            throw files.collision()
        }
        // Never let change(_:to:) turn a new recording into a replacement,
        // or append an old take whose only surviving owner is a copy.
        guard !blocks.contains(where: { $0.recording?.take == targetID }) else { throw files.collision() }
        let clips = try readClips()
        guard !clips.isEmpty else {
            let unfinished = try retire(complete: 0)
            let message = unfinished ? Self.unfinishedGuidance
                : String(localized: "没有可恢复的完整音频片段。")
            error = message
            if !recovery {
                if unfinished { failCommit(message, keptDraft: true, rawAudio: true) }
                else { clearCommitFailure(targetID) }
            }
            return false
        }
        var item = board.blocks.first(where: { $0.id == appendID }) ?? BoardBlock(id: targetID, kind: .recording,
            title: String(localized: "录音 · ") + Date().formatted(date: .abbreviated, time: .shortened), frame: CGRect(x: 0, y: 0, width: 340, height: 126))
        if item.id == targetID {
            if let placement { item.frame = placement; item.rotation = angle }
            else { item.center(at: startPoint) }
        }
        var recording = item.recording ?? Recording()
        let offset = recording.duration
        let pending = PendingTranscription(id: item.id, take: targetID, firstClip: recording.clips.count,
                                           previousPartial: recording.partial)
        // A recovered target can be longer than it was when capture began.
        // Render uses clip durations. Allow at most one AAC frame of trailing
        // padding on the last clip and keep every byte of every container.
        var end = offset
        for (index, clip) in clips.enumerated() {
            let remaining = 86400 - end
            let padding = index == clips.count - 1 ? 1024.0 / AudioCapture.rate : 0
            guard remaining > 0, clip.duration <= remaining + padding else { throw files.collision() }
            let length = min(clip.duration, remaining)
            recording.clips.append(length == clip.duration ? clip : .init(duration: length, audio: clip.audio))
            end += length
        }
        let admitted = recording.clips.count - pending.firstClip
        guard admitted == clips.count else { throw files.collision() }
        recording.take = targetID
        recording.peaks += peaks
        let total = recording.duration
        recording.ink.merge(ink.mapValues { min(total, $0 + offset) }) { old, _ in old }
        recording.marks += marks.map { min(total, $0 + offset) }
        recording.summary = []
        if offset > 0 { recording.partial = true }
        guard recording.valid else {
            if !recording.fitsClipLimits { throw files.collision() }
            throw RecordingError("录音数据需要检查")
        }
        item.recording = recording
        guard item.valid, blocks.count < board.store.blockLimit || appendID == item.id else { throw RecordingError("画板已超出存储上限") }
        previousPartial = pending.previousPartial
        board.change(item.id, to: item)
        guard board.blocks.contains(where: { $0.id == item.id && $0.recording?.take == targetID }) else {
            throw CocoaError(.fileWriteUnknown)
        }
        board.save()
        if board.status == .saved {
            finishSaved(complete: admitted, restored: recovery)
        } else {
            let message = String(localized: "录音未能写入画板，草稿已保留。 ") + RecordingFailure(board.saveFailure).guidance
            error = message
            failCommit(message, keptDraft: true, awaitingBlockID: item.id)
        }
        itemID = item.id; elapsed = offset
        invalidateInk()
        if let url = transcriptionURL, let bytes = try? PropertyListEncoder().encode(pending) {
            try? bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        if speech == nil { recognize(.files(clips), appendOffset: offset) }
        return board.status == .saved && commitFailure?.take != targetID
    }

    func update(_ edit: (inout Recording) -> Void) {
        guard var item, var data = item.recording else { return }
        edit(&data)
        guard data.valid else { error = String(localized: "录音数据超出限制"); return }
        item.recording = data
        board?.change(item.id, to: item)
    }

    func mark() {
        let used = capturing ? previousBookmarks + marks.count : (note?.marks.count ?? 0)
        guard used < Recording.bookmarkLimit else {
            error = String(localized: "这段录音的书签已满。请在「书签」中移除不再需要的标记，或开始新录音。", table: "Recording")
            return
        }
        if capturing {
            marks.append(elapsed); try? checkpoint()
        } else {
            update { $0.marks.append(elapsed); $0.marks.sort() }
            tab = 2; expanded = true
        }
    }

    func transcribe() {
        guard !locked, let data = note else { return }
        error = ""
        recognize(.files(data.clips))
    }

    private func recognize(_ input: SpeechSamples, liveID: String? = nil, appendOffset: Double? = nil) {
        let engine = VoiceEngine.current, locale = language
        let id = itemID
        let take = liveID ?? note?.take
        if liveID == nil { busy = String(localized: "正在本机转写…"); tab = 0 }
        let job = speechWork.begin()
        speech = Task(priority: liveID == nil ? .utility : .userInitiated) { [weak self] in
            // Captions are transient previews, not the transcript. Keep only the
            // newest pending preview instead of enqueuing a MainActor task per callback.
            let (previews, feed) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let render = Task { @MainActor [weak self] in
                for await value in previews {
                    guard !Task.isCancelled, let self, self.speechWork.owns(job) else { return }
                    self.caption = value
                }
            }
            defer {
                feed.finish()
                render.cancel()
                self?.finishSpeech(job)
            }
            let scheduler = LocalWorkScheduler.shared
            do {
                try Task.checkCancellation()
                try await scheduler.beginSpeech(live: liveID != nil)
                defer { scheduler.endSpeech() }
                if liveID == nil { try await scheduler.checkpoint(.recordedSpeech) }
                let rows = try await SpeechNotes.recognize(input, engine: engine, locale: locale) { value in
                    _ = feed.yield(value)
                }
                try Task.checkCancellation()
                guard let self, self.speechWork.owns(job) else { return }
                guard let current = self.note, current.take == take, liveID != nil || self.itemID == id else {
                    self.cancelTask()
                    return
                }
                guard !rows.isEmpty else { throw RecordingError("未识别到语音，原录音已保留。") }
                self.clearTranscription()
                let offset = liveID != nil ? self.durationBefore : appendOffset ?? 0
                self.update { data in
                    if offset == 0 { data.transcript = []; data.partial = false }
                    else { data.partial = data.transcript.isEmpty || self.previousPartial }
                    data.transcript += rows.map { .init(time: min(data.duration, $0.time + offset), text: $0.text) }
                    data.summary = []
                }
                self.tab = 0
            } catch {
                guard !Task.isCancelled, let self, self.speechWork.owns(job) else { return }
                self.clearTranscription()
                self.error = error.localizedDescription
            }
        }
    }

    func summarize(using account: CloudAccount, local: Bool = false, refresh: Bool = false) {
        guard !locked, let data = note, !data.transcript.isEmpty else { return }
        if data.partial { error = String(localized: "续录后文稿不完整。请先重新转写全部录音，再生成总结。"); return }
        let id = itemID
        error = ""
        expanded = true; tab = 1
        let taskName = local ? String(localized: "正在本机摘录…") : String(localized: "AI 助手正在提取重点…")
        busy = taskName
        let recording = [anchor?.lastPathComponent ?? "", id ?? "", data.take ?? ""].joined(separator: "/")
        let job = speechWork.begin()
        speech = Task(priority: .background) { [weak self] in
            defer { self?.finishSpeech(job) }
            do {
                try Task.checkCancellation()
                let rows = try await SpeechNotes.summarize(data.transcript, account: account, recording: recording,
                                                           local: local, refresh: refresh) { current, count in
                    try Task.checkCancellation()
                    guard let self, self.speechWork.owns(job), self.itemID == id, self.note?.transcript == data.transcript else {
                        throw RecordingError(String(localized: "资料已改变，请重新提问"))
                    }
                    self.busy = "\(taskName) \(current)/\(count)"
                }
                try Task.checkCancellation()
                if let self, self.speechWork.owns(job), self.itemID == id, self.note?.transcript == data.transcript {
                    self.update { $0.summary = rows; $0.generated = !local }
                }
            } catch {
                if !Task.isCancelled, let self, self.speechWork.owns(job) { self.error = error.localizedDescription }
            }
        }
    }
    private func clearTranscription() {
        if let url = transcriptionURL { try? FileManager.default.removeItem(at: url) }
    }
    func cancelTask() {
        clearTranscription()
        stopTask()
    }
    private func finishSpeech(_ job: UUID) {
        guard speechWork.finish(job) else { return }
        speech = nil; busy = ""; caption = ""
    }

    private func stopTask() {
        // Revoke UI/file ownership before cooperative cancellation. A late
        // callback or defer from this job must not clear its successor.
        speechWork.invalidate()
        speech?.cancel(); speech = nil; busy = ""; caption = ""
    }

    // Card taps and search must never act on a different recording while busy.
    func selectForReview(_ item: BoardBlock) -> Bool {
        cancelQuestionPlayback()
        guard item.recording != nil else { return false }
        guard !capturing, !preparing, busy.isEmpty || itemID == item.id else {
            board?.issue = String(localized: "请先完成当前录音或转写，再打开另一段录音。", table: "Recording")
            return false
        }
        if itemID != item.id { open(item) }
        return itemID == item.id
    }

    func open(_ item: BoardBlock, at time: Double = 0, play: Bool = false) {
        guard !locked, let note = item.recording else { return }
        if item.id != itemID { close(); itemID = item.id; invalidateInk() }
        if play { seek(time, start: true) }
        else if !playing { elapsed = min(note.duration, max(0, time)) }
    }

    func close() {
        cancelQuestionPlayback()
        guard !capturing else { return }
        stopTask(); pause(); player = nil; itemID = nil; elapsed = 0; invalidateInk()
        expanded = false; tab = 0
    }
    func leave() {
        cancelPendingStart()
        finish(); close()
    }
    private func deactivate() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    func pause() {
        timer?.cancel(); timer = nil
        if playing { player?.pause(); playing = false; deactivate() }
    }
    func togglePlay() {
        cancelQuestionPlayback()
        if playing { pause() }
        else { seek(elapsed >= (note?.duration ?? 0) - 0.05 ? 0 : elapsed, start: true) }
    }

    func seek(_ time: Double, start: Bool = false) {
        guard !dictating, let note else { return }
        let play = start || playing
        elapsed = min(note.duration, max(0, time))
        if elapsed >= note.duration { pause(); return }
        if !play { return }
        var base = 0.0
        for (index, clip) in note.clips.enumerated() {
            defer { base += clip.duration }
            guard base + clip.duration > elapsed else { continue }
            do {
                if !playing {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .spokenAudio)
                    try session.setActive(true)
                }
                if player == nil || index != clipIndex {
                    player = try AVAudioPlayer(data: clip.audio, fileTypeHint: AVFileType.m4a.rawValue)
                    player?.enableRate = true
                }
                clipIndex = index; clipBase = base
                player?.currentTime = elapsed - base
                player?.rate = rate
                guard player?.play() == true else { throw RecordingError("无法播放这一段录音") }
                playing = true
                if timer == nil {
                    timer = Task { [weak self] in
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .milliseconds(90)) } catch { break }
                            self?.tick()
                        }
                    }
                }
            } catch { pause(); deactivate(); self.error = error.localizedDescription }
            return
        }
    }

    func tick() {
        guard let player, let note, note.clips.indices.contains(clipIndex) else { close(); return }
        elapsed = clipBase + player.currentTime
        if !player.isPlaying {
            seek(clipBase + note.clips[clipIndex].duration, start: true)
            return
        }
        if skipSilence && !note.peaks.isEmpty {
            let scale = Double(note.peaks.count) / note.duration
            let i = Int(elapsed * scale)
            let j = Recording.firstAudiblePeak(in: note.peaks, from: i)
            if Double(j-i)/scale > 0.9 { seek(Double(j)/scale - 0.12) }
        }
        guard followInk, let board else { return }
        if let (key, rect) = inkMap(board, note).latest(at: elapsed), lastInk != key {
            lastInk = key
            board.highlightSearch(rect)
        }
    }

    func tapInk(_ location: CGPoint) -> Bool {
        guard let board, let note, followInk, !capturing, !note.ink.isEmpty else { return false }
        guard let key = inkMap(board, note).key(at: location, margin: 12 / board.canvas.zoomScale),
              let time = note.ink[key] else { return false }
        cancelQuestionPlayback()
        seek(max(0, time - 3), start: true)
        return true
    }

    func reveal(_ time: Double) {
        guard let board, let note else { return }
        guard let bounds = inkMap(board, note).nearest(to: time)
        else { error = String(localized: "附近没有关联的笔迹。"); return }
        board.go(to: CGPoint(x: bounds.midX, y: bounds.midY), animated: false)
        board.highlightSearch(bounds)
        expanded = false
    }
}

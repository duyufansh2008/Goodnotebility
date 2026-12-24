import os
import PencilKit
import SwiftUI

/// The queue orders complete disk transactions. The lock protects only the
/// last accepted receipt, never disk I/O, PencilKit, or a MainActor callback.
private struct CanvasSaveSequence: Sendable {
    let writer = DispatchQueue(label: "bar.miles.write.autosave", qos: .userInitiated)
    private let receipt = OSAllocatedUnfairLock(initialState: BoardStore.JournalFiles?.none)

    func bind(_ files: BoardStore.JournalFiles) {
        dispatchPrecondition(condition: .onQueue(writer))
        receipt.withLock { $0 = files }
    }

    func expected() throws -> BoardStore.JournalFiles {
        dispatchPrecondition(condition: .onQueue(writer))
        guard let files = receipt.withLock({ $0 }) else { throw BoardStore.SaveConflict() }
        return files
    }
}

@MainActor
final class CanvasAutosave {
    fileprivate var saveFailure = CanvasController.SaveFailure.other
    fileprivate var snapshotInFlight: Int?
    fileprivate var needsSnapshot = false
    fileprivate var backgroundSave = UIBackgroundTaskIdentifier.invalid
    fileprivate var pendingSave: Task<Void, Never>?
    fileprivate var firstDirty: ContinuousClock.Instant?
    fileprivate var saveDeadline = ContinuousClock.now
    fileprivate let changeSession = UUID()
    fileprivate var changeSequence = 0
    fileprivate var pendingScope = NotebookChangeSet.Scope.viewport
    fileprivate var durableChanges = [NotebookChangeSet]()
    fileprivate var contentRevision = 0
    fileprivate let saveSequence = CanvasSaveSequence()
    fileprivate var revision = 0
    fileprivate struct JournalBase: Sendable {
        let id: UUID
        let native: PKDrawing
        let suffix: BoardStore.InkSuffix
        let contentRevision: Int
        // Continuous PDF pages stored in the checkpoint this ticket extends.
        let pages: [String: Int]

        // Position-only saves have the same commit and receipt semantics on
        // both paths. The caller has proved there is no new content.
        func writePosition(_ overrides: [String: Int], zoom: CGFloat, center: CGPoint,
                           to destination: BoardStore, on sequence: CanvasSaveSequence) throws
            -> (ticket: Self, change: NotebookChangeSet.Commit) {
            let expected = try sequence.expected()
            guard expected.base != nil else { throw BoardStore.SaveConflict() }
            let (after, committed) = try destination.saveInkSuffix(suffix.withReadingPages(overrides),
                zoom: zoom, center: center, base: id, expected: expected)
            sequence.bind(after)
            let ticket = Self(id: id, native: native, suffix: committed, contentRevision: contentRevision, pages: pages)
            let delta: NotebookChangeSet.Scope = overrides == suffix.readingPages ? .viewport : .readingPage
            return (ticket, .init(before: expected, after: after, checkpoint: id, scope: delta, center: center))
        }
    }
    fileprivate var baseline: JournalBase?
    fileprivate var journalGeneration = 0
    fileprivate var retryAttempt = 0
    fileprivate var lastCheckpoint = ContinuousClock.now
    fileprivate var lastSnapshotMS: (prepare: Double, write: Double)?

    func bind(_ files: BoardStore.JournalFiles) {
        let sequence = saveSequence
        sequence.writer.sync { sequence.bind(files) }
    }

    func installBase(_ id: UUID, native: PKDrawing, pages: [String: Int]) {
        baseline = JournalBase(id: id, native: native, suffix: .init([]), contentRevision: contentRevision, pages: pages)
    }

    fileprivate func cancelPending() {
        pendingSave?.cancel()
        pendingSave = nil
        firstDirty = nil
    }
}

extension CanvasController {
    /// Rollback switch: when disabled, reading position changes take the
    /// original full-checkpoint path without touching stored data.
    nonisolated static let lightweightReadingPositionKey = "lightweightReadingPosition"
    nonisolated static var lightweightReadingPositionEnabled: Bool {
        UserDefaults.standard.object(forKey: lightweightReadingPositionKey) as? Bool ?? true
    }

    enum SaveIntent: Equatable {
        case ink(appendable: Bool)
        case erase
        case object(scope: NotebookChangeSet.Scope)
        case content(scope: NotebookChangeSet.Scope)
        case readingPage
        case viewport
        case toolPreference
        case navigation(scope: NotebookChangeSet.Scope)

        fileprivate var registration: (incremental: Bool, viewportOnly: Bool, navigation: Bool,
                                      scope: NotebookChangeSet.Scope, contentChange: Bool) {
            switch self {
            case .viewport:
                return (true, true, false, .viewport, false)
            case .ink(let appendable):
                return (appendable, false, false, .all, true)
            case .erase:
                return (false, false, false, .all, true)
            case .object(let scope), .content(let scope):
                return (false, false, false, scope, true)
            case .toolPreference:
                return (false, false, false, .all, true)
            case .navigation(let scope):
                return (false, false, true, scope, true)
            case .readingPage:
                guard CanvasController.lightweightReadingPositionEnabled else {
                    return (false, false, true, .all, true)
                }
                return (true, false, true, .readingPage, false)
            }
        }
    }

    nonisolated static func continuousPages(in blocks: [BoardBlock]) -> [String: Int] {
        var pages = [String: Int]()
        for block in blocks where block.continuousPDF { pages[block.id] = block.page }
        return pages
    }

    enum SaveFailure: Equatable {
        case space, access, conflict, other
        init(_ error: Error) {
            if error is BoardStore.SaveConflict { self = .conflict; return }
            var value = error as NSError
            for _ in 0..<4 {
                if value.domain == NSCocoaErrorDomain {
                    switch CocoaError.Code(rawValue: value.code) {
                    case .fileWriteOutOfSpace: self = .space; return
                    case .fileWriteNoPermission, .fileWriteVolumeReadOnly: self = .access; return
                    default: break
                    }
                } else if value.domain == NSPOSIXErrorDomain {
                    if value.code == Int(ENOSPC) { self = .space; return }
                    if [Int(EACCES), Int(EPERM), Int(EROFS)].contains(value.code) { self = .access; return }
                }
                guard let next = value.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
                value = next
            }
            self = .other
        }
        var guidance: String {
            switch self {
            case .space: return String(localized: "本机空间不足。请保留当前笔记，腾出空间后重试。", table: "Canvas")
            case .access: return String(localized: "目前无法写入这个位置。请保留当前笔记，恢复写入权限后重试。", table: "Canvas")
            case .conflict: return String(localized: "原件已更改，未覆盖原件。请把当前修改另存为副本。", table: "Canvas")
            case .other: return String(localized: "修改还没有保存。请不要退出应用，可以重试或另存副本。", table: "Canvas")
            }
        }
    }

    var lastSnapshotMS: (prepare: Double, write: Double)? { autosave.lastSnapshotMS }
    var saveFailure: SaveFailure { autosave.saveFailure }
    var durableChanges: [NotebookChangeSet] { autosave.durableChanges }
    var contentRevision: Int { autosave.contentRevision }

    func changed(_ intent: SaveIntent) {
        guard ready else { return }
        let registration = intent.registration
        if !registration.viewportOnly && !registration.navigation { invalidateReturnHistory() }
        if !registration.viewportOnly {
            // An explicit page selection or edit supersedes any interrupted drag.
            viewport.cancelReadingScroll()
            autosave.pendingScope = autosave.pendingScope.adding(registration.scope)
            if registration.contentChange {
                autosave.contentRevision &+= 1
                voice.invalidateInk()
            }
        }
        if !registration.incremental || isFocused {
            autosave.baseline = nil
            autosave.journalGeneration &+= 1
        }
        autosave.retryAttempt = 0
        if status == .saved {
            // Drop the editor-only share before evolving its copy-on-write state.
            // A visible reader can keep displaying the last saved revision.
            if offerSavedWindow != nil { NotebookWindowWorkset.shared.dropSeed(at: store.url) }
            publishStatus(.pending)
        }
        autosave.revision &+= 1
        let now = ContinuousClock.now
        autosave.saveDeadline = min(now + .milliseconds(450), (autosave.firstDirty ?? now) + .seconds(2))
        // One sleeper per burst, including a long pan. Keep the original
        // upper bound on unsaved work even with 120 viewport updates per second.
        guard autosave.firstDirty == nil else { return }
        autosave.firstDirty = now
        autosave.pendingSave?.cancel()
        autosave.pendingSave = Task { [weak self] in
            while let deadline = self?.autosave.saveDeadline {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard !Task.isCancelled else { return }
                guard self?.autosave.saveDeadline == deadline else { continue }
                self?.autosave.firstDirty = nil
                self?.writeSnapshot()
                return
            }
        }
    }

    private func saved(_ commit: NotebookChangeSet.Commit) {
        if let id = store.bookID, commit.after?.base != nil {
            // Intermediate or superseded writes intentionally have no narrow
            // scope. Only the next contiguous acknowledgment is eligible.
            let contiguous = autosave.durableChanges.last?.commit.after == commit.before
            let event = NotebookChangeSet.Commit(before: commit.before, after: commit.after,
                checkpoint: commit.checkpoint, scope: contiguous ? commit.scope : .all, center: commit.center)
            autosave.changeSequence &+= 1
            if !contiguous { autosave.durableChanges.removeAll(keepingCapacity: true) }
            autosave.durableChanges.append(NotebookChangeSet(notebookID: id, url: store.url, session: autosave.changeSession,
                sequence: autosave.changeSequence, previousCheckpoint: autosave.durableChanges.last?.commit.checkpoint,
                contentRevision: contentRevision, commit: event))
            if autosave.durableChanges.count > 32 { autosave.durableChanges.removeFirst() }
        } else { autosave.durableChanges.removeAll() }
        NotebookChangeSet.Ledger.shared.publish(autosave.durableChanges, at: store.url)
        autosave.pendingScope = .viewport
        publishStatus(.saved)
        publishSavedRevision(contentRevision)
        if !editedBlocks.isEmpty {
            let changed = allBlocks.filter { editedBlocks.contains($0.id) }
            editedBlocks.removeAll()
            if !changed.isEmpty { onSavedBlocks?(changed) }
        }
    }

    private func retry(_ error: Error) {
        DeviceEvents.record(.saveFailed)
        autosave.saveFailure = SaveFailure(error)
        publishStatus(.failed)
        // A known conflict, read-only destination or full disk requires a
        // user action. Retry transient/unclassified failures as before.
        guard autosave.saveFailure == .other, autosave.retryAttempt < 4 else { return }
        let delay = 1 << autosave.retryAttempt
        autosave.retryAttempt += 1
        autosave.pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.writeSnapshot()
        }
    }

    private func journalCandidate() -> (base: CanvasAutosave.JournalBase, overrides: [String: Int])? {
        guard !isFocused, let base = autosave.baseline,
              autosave.lastCheckpoint.duration(to: .now) < .seconds(300) else { return nil }
        // Every continuous PDF must still belong to this exact checkpoint.
        let current = Self.continuousPages(in: blocks)
        guard current.count == base.pages.count, current.keys.allSatisfy({ base.pages[$0] != nil }) else { return nil }
        let overrides = current.filter { base.pages[$0.key] != $0.value }
        guard overrides.count <= BoardStore.readingPageLimit else { return nil }
        return (base, overrides)
    }

    private func writeSnapshot() {
        guard !committingNotebookEdit else { return }
        #if DEBUG
        let preparing = store.saveMeter.map { _ in ProcessInfo.processInfo.systemUptime }
        #endif
        captureNativeChanges()
        // A new edit schedules its own save. Do not start a second writer.
        guard autosave.firstDirty == nil else { return }
        guard autosave.snapshotInFlight == nil else { autosave.needsSnapshot = true; return }
        let current = autosave.revision
        autosave.snapshotInFlight = current
        let destination = store
        let sequence = autosave.saveSequence
        let generation = autosave.journalGeneration
        let candidate = journalCandidate()
        let base = candidate?.base
        // Do not use the old ticket if this operation replaces the checkpoint.
        // Reinstall a successful ticket only when no incompatible edit intervened.
        autosave.baseline = nil
        let prepare = BoardSignposts.begin("Prepare autosave")
        // Freeze model values on the main actor, never read a live view from
        // the writer. Focus mode still merges the original layers here.
        let zoom = canvas.zoomScale, center = boardCenter
        // A previously queued ink save can also capture an intermediate
        // viewport. Its eventual lift must compare against that last write.
        notePinchSnapshot()
        let start = ProcessInfo.processInfo.systemUptime
        let content = contentRevision
        let scope = autosave.pendingScope
        let pageLayout = pages
        let contentSaved = base?.contentRevision == content
        let readingPages = candidate?.overrides ?? [:]
        let native = canvas.drawing
        let deferred = !isFocused
        let origin = inkOrigin
        let palette = deferred ? originalInk : [:]
        let mayAppend = deferred && !inkBusy && !darkPaper && palette.isEmpty && !hasNativeContact
        let snapshot: Board = deferred
            ? Board(drawing: native, zoom: zoom, center: center, blocks: blocks,
                    paper: paper, pages: pages, tools: tools, inkGroups: inkGroups)
            : scene
        let preparation = ProcessInfo.processInfo.systemUptime - start
        BoardSignposts.end("Prepare autosave", prepare)
        #if DEBUG
        let enqueued = preparing.map { _ in ProcessInfo.processInfo.systemUptime }
        #endif
        sequence.writer.async { [weak self] in
            let interval = BoardSignposts.begin("Autosave")
            defer { BoardSignposts.end("Autosave", interval) }
            let started = ProcessInfo.processInfo.systemUptime
            let result = Result<(ticket: CanvasAutosave.JournalBase?, checkpoint: Bool, change: NotebookChangeSet.Commit), Error> {
                if let base {
                    if contentSaved {
                        let position = try base.writePosition(readingPages, zoom: zoom, center: center,
                                                              to: destination, on: sequence)
                        return (position.ticket, false, position.change)
                    }
                    if mayAppend, let added = BoardStore.cumulativeSuffix(native, after: base.native,
                                                                          keeping: base.suffix.strokes, origin: origin) {
                        let expected = try sequence.expected()
                        let suffix = BoardStore.InkSuffix(added, readingPages: readingPages)
                        let (after, committed) = try destination.saveInkSuffix(suffix, zoom: zoom, center: center,
                                                                               base: base.id, expected: expected)
                        sequence.bind(after)
                        let ticket = CanvasAutosave.JournalBase(id: base.id, native: native,
                                                 suffix: committed, contentRevision: content, pages: base.pages)
                        // Only the writer has proved the full saved prefix is
                        // unchanged. Never infer append geometry from a live
                        // delegate callback or a mere difference in counts.
                        let bounds = suffix.strokes.dropFirst(base.suffix.strokes.count).map(\.renderBounds)
                        let region = NotebookChangeSet.Region.make(bounds, pages: pageLayout)
                        let delta: NotebookChangeSet.Scope
                        // The tail is relative to the checkpoint, but a change
                        // receipt is relative to the preceding committed tail.
                        let pageChanged = readingPages != base.suffix.readingPages
                        if !pageChanged {
                            delta = region.map { .appendedInk($0) } ?? .all
                        } else {
                            // Ink and a page change cannot narrow either consumer.
                            delta = .all
                        }
                        return (ticket, false, .init(before: expected, after: after,
                                                    checkpoint: base.id, scope: delta, center: center))
                    }
                }
                let expected = try sequence.expected()
                var complete = snapshot
                if deferred {
                    complete.drawing = Self.canonicalInk(native, origin: origin, originalInk: palette)
                }
                let (id, after) = try destination.saveRevision(complete, expected: expected)
                sequence.bind(after)
                let ticket = deferred
                    ? CanvasAutosave.JournalBase(id: id, native: native, suffix: .init([]), contentRevision: content,
                                                 pages: CanvasController.continuousPages(in: complete.blocks)) : nil
                return (ticket, true, .init(before: expected, after: after,
                                             checkpoint: id, scope: scope, center: complete.center))
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            DispatchQueue.main.async { [weak self] in
                #if DEBUG
                if let preparing, let enqueued, let meter = destination.saveMeter {
                    let callback = ProcessInfo.processInfo.systemUptime
                    meter.withLock {
                        $0.snapshots += 1
                        $0.mainPreparationMS += (enqueued - preparing) * 1000
                        $0.writerQueueMS += (started - enqueued) * 1000
                        $0.writerMS += elapsed * 1000
                        $0.callbackQueueMS += (callback - started - elapsed) * 1000
                    }
                }
                #endif
                guard let self, self.autosave.snapshotInFlight == current else { return }
                if case let .success(commit) = result {
                    if commit.checkpoint {
                        self.autosave.lastSnapshotMS = (preparation * 1000, elapsed * 1000)
                        self.autosave.lastCheckpoint = .now
                    }
                    if self.autosave.journalGeneration == generation { self.autosave.baseline = commit.ticket }
                } else if case let .failure(error) = result, !(error is BoardStore.SaveConflict),
                          self.autosave.journalGeneration == generation {
                    self.autosave.baseline = base
                }
                self.autosave.snapshotInFlight = nil
                let queued = self.autosave.needsSnapshot
                self.autosave.needsSnapshot = false
                if case let .failure(error) = result, error is BoardStore.SaveConflict {
                    // Keep the live edits in memory, but never retry over the
                    // external file. Synchronous saves use the same guard.
                    self.autosave.cancelPending()
                    self.endBackgroundSave()
                    self.retry(error)
                    return
                }
                if self.autosave.revision != current {
                    if self.status != .saved {
                        if self.autosave.backgroundSave != .invalid { self.expediteAutosave() }
                        else if queued { self.writeSnapshot() }
                    } else {
                        self.endBackgroundSave()
                    }
                    return
                }
                self.endBackgroundSave()
                switch result {
                case let .success(commit): self.saved(commit.change)
                case let .failure(error): self.retry(error)
                }
            }
            // Acknowledge the atomic replacement without waiting for optional
            // history bookkeeping. Keep archiving on the same serial queue.
            if case let .success(commit) = result, commit.checkpoint, let after = commit.change.after {
                try? destination.archiveAutosave(expected: after)
            }
        }
    }

    // Start at the inactive transition, before UIKit suspends the app. Unlike
    // switching notebooks, suspending does not require a synchronous success
    // veto. All durable writes still go through the same serialized writer.
    func saveForInactivity() {
        guard ready, !committingNotebookEdit else { return }
        captureNativeChanges()
        checkpointViewportBeforeLeaving()
        guard status != .saved else { return }
        if autosave.backgroundSave == .invalid {
            autosave.backgroundSave = UIApplication.shared.beginBackgroundTask(withName: "Save notebook") {
                // UIKit calls the expiration handler on the main thread.
                MainActor.assumeIsolated { self.endBackgroundSave() }
            }
            if autosave.backgroundSave == .invalid {
                save()
                return
            }
        }
        if autosave.snapshotInFlight != autosave.revision { expediteAutosave() }
    }

    private func expediteAutosave() {
        autosave.cancelPending()
        writeSnapshot()
    }

    private func endBackgroundSave() {
        guard autosave.backgroundSave != .invalid else { return }
        let token = autosave.backgroundSave
        autosave.backgroundSave = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    /// A copy gets its own notebook, never a write against the stale source
    /// receipt. Do not snapshot transient interactions or an unfinished take.
    func recoveryScene(for source: Notebook) throws -> Board {
        guard source.store.url == store.url, ready, status == .failed,
              !committingNotebookEdit, !typingOnCanvas, inlineText == nil, !voice.locked, !inkBusy,
              !hasUnreportedInk, !canvas.isDragging, !canvas.isDecelerating, !canvas.isTracking,
              !zoomingBoard, !canvas.isZooming, canvas.drawingGestureRecognizer.state == .possible,
              moving == nil, transformSource == nil, !isFocused else { throw CocoaError(.userCancelled) }
        // No editor commit, writer, receipt, or undo entry is produced here.
        return scene
    }

    private var canCommitReadingPosition: Bool {
        guard status == .pending, Self.lightweightReadingPositionEnabled, !store.practiceLayout,
              !inkBusy, !hasNativeContact, !voice.locked, !typingOnCanvas, !zoomingBoard,
              !canvas.isZooming, !canvas.isDragging, !canvas.isTracking, !canvas.isDecelerating,
              moving == nil, transformSource == nil, autosave.snapshotInFlight == nil,
              autosave.backgroundSave == .invalid else { return false }
        return autosave.pendingScope == .viewport || autosave.pendingScope == .readingPage
    }

    func save() { saveSynchronously(leavingNotebook: false) }

    func saveBeforeNotebookDeparture() { saveSynchronously(leavingNotebook: true) }

    private func saveSynchronously(leavingNotebook: Bool) {
        guard ready, !committingNotebookEdit else { return }
        flushCanvasText()
        captureNativeChanges()
        checkpointViewportBeforeLeaving()
        guard status != .saved else { return }
        defer { endBackgroundSave() }
        // The shelf and notebook picker must observe a synchronous success
        // before navigating. Keep full compaction for ink (even committed
        // journal ink), failures, in-flight writes and all other boundaries.
        if leavingNotebook, canCommitReadingPosition,
           let candidate = journalCandidate(), candidate.base.contentRevision == contentRevision,
           candidate.base.suffix.strokes.isEmpty {
            let zoom = canvas.zoomScale, center = boardCenter
            let sequence = autosave.saveSequence, destination = store
            prepareSynchronousCheckpoint()
            do {
                let position = try sequence.writer.sync {
                    try candidate.base.writePosition(candidate.overrides, zoom: zoom, center: center,
                                                     to: destination, on: sequence)
                }
                autosave.baseline = position.ticket
                saved(position.change)
            } catch { retry(error) }
            return
        }
        prepareSynchronousCheckpoint()
        // The full checkpoint supersedes any queued completion. A late
        // callback must not restore its older ticket after this serial write.
        do { acceptSynchronousCheckpoint(try writeCheckpoint(scene, scope: autosave.pendingScope)) }
        catch { retry(error) }
    }

    func prepareSynchronousCheckpoint() {
        autosave.cancelPending()
        autosave.needsSnapshot = false
        autosave.snapshotInFlight = nil
        autosave.revision &+= 1
        autosave.journalGeneration &+= 1
        autosave.baseline = nil
    }

    func writeCheckpoint(_ snapshot: Board, scope: NotebookChangeSet.Scope) throws -> NotebookChangeSet.Commit {
        let sequence = autosave.saveSequence, destination = store
        return try sequence.writer.sync {
            let expected = try sequence.expected()
            let (id, after) = try destination.saveRevision(snapshot, expected: expected)
            sequence.bind(after)
            return NotebookChangeSet.Commit(before: expected, after: after, checkpoint: id, scope: scope, center: snapshot.center)
        }
    }

    func acceptSynchronousCheckpoint(_ commit: NotebookChangeSet.Commit) {
        if !isFocused {
            autosave.installBase(commit.checkpoint, native: canvas.drawing,
                                 pages: Self.continuousPages(in: blocks))
        }
        autosave.lastCheckpoint = .now
        saved(commit)
        let sequence = autosave.saveSequence, destination = store
        if let after = commit.after { sequence.writer.async { try? destination.archiveAutosave(expected: after) } }
    }
}

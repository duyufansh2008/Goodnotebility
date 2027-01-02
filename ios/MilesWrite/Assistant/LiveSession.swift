import SwiftUI
import os
import Observation
import AVFoundation

struct LiveWindow<Content: View>: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var session = LiveSession()
    @ViewBuilder let content: () -> Content
    @Environment(\.scenePhase) private var phase

    private var ownerScope: TutorCanvasShortcutScope? {
        guard !account.workspaceLocked, library.workspaceIsReadable,
              UIApplication.shared.isProtectedDataAvailable else { return nil }
        return .init(generation:account.generation,workspace:library.workspace,book:library.current.id,canvas:library.canvasID)
    }

    var body: some View {
        content()
            .environment(session)
            .onChange(of:account.workspaceLocked || !library.workspaceIsReadable) { _, locked in if locked { session.end() } }
            .onChange(of:account.generation) { _,_ in session.end() }
            .onChange(of:library.workspace) { _,_ in session.end() }
            .onChange(of:ownerScope) { _, scope in session.invalidateBackgroundMemoRecovery(unless:scope) }
            .onChange(of:phase) { _, next in
                if next == .background { session.suspendForBackground(ownedBy:ownerScope) }
                else if next == .inactive && (session.input.listening || session.phase == .finalizing || session.turn != nil || session.speech.current != nil) { session.interrupt() }
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in session.end() }
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { notice in
                if (notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                    session.interrupt()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { _ in
                if !LiveSession.hasHeadset { session.stopMonitoring() }
            }
            .onReceive(NotificationCenter.default.publisher(for:TutorPermissions.revoked)) { notification in
                if notification.object as? String == TutorVault.scope(subject:account.subject,personal:account.inAccountWorkspace) {
                    session.end()
                }
            }
            .onDisappear { session.end() }
    }
}

enum LivePhase: Equatable {
    case idle, preparing, listening, finalizing, working, answering, speaking, writing, paused

    enum Press { case wait, finish, speak }
    var press: Press {
        switch self {
        case .preparing, .finalizing: .wait
        case .listening: .finish
        default: .speak
        }
    }
}

/// End a turn only after both speech and a trailing quiet interval. A
/// room-noise sample or a speech asset download is not a message.
struct LiveGate {
    private var noise = 18.0
    private var lastSpeech: Double?
    private var began: Double?
    private var latestSample = 0.0
    private var latestWords: Double?

    private var unfinished = false
    private var pause = 1.05
    private(set) var settling = false

    mutating func transcribed(_ text: String = "") {
        latestWords = latestSample
        let words = text.tutorTrim.lowercased()
        let last = words.split(whereSeparator:{ !$0.isLetter }).last.map(String.init) ?? ""
        unfinished = ["因为","因為","所以","然后","然後","跟住","仲有","即係","如果","但是","不過",
                      "还有","以及","比如","我想问","我想問","等一下","等陣","，",","].contains(where:words.hasSuffix)
            || ["because","and","then","but","if","so","when","or","the"].contains(last)
        if let began, words.count > 2 {
            let rhythm = (latestSample-began)/Double(words.count)
            pause = min(1.55,max(0.95,0.85+rhythm))
        }
        settling = false
    }

    mutating func sample(_ level: UInt8, at time: Double) -> Bool {
        latestSample = time
        settling = false
        let value = Double(level)
        if value > min(130,max(42,noise*1.7)) {
            if began == nil { began = time }
            lastSpeech = time
        } else { noise = 0.93*noise + 0.07*value }
        if let lastSpeech, let began, lastSpeech-began > 0.12 {
            // A new partial may arrive after a pause in the meter. Let the
            // recognizer settle before closing the stream on a short breath.
            settling = !unfinished && latestWords != nil && time-lastSpeech > 0.52 && time-(latestWords ?? 0) > 0.3
            return time-lastSpeech > (unfinished ? 2.3 : pause) && time-(latestWords ?? 0) > 0.65
        }
        // Soft speech may be below the meter threshold. A stalled partial
        // transcript alone must never end a turn while the user is talking.
        guard let latestWords else { return false }
        return time-max(latestWords,lastSpeech ?? 0) > (unfinished ? 2.3 : 2)
    }
}

@MainActor @Observable
final class LiveSession {
    struct Turn: Identifiable {
        let id = UUID()
        let text: String
        var pinID: UUID?
    }
    struct Memo: Identifiable {
        var id = UUID()
        let text: String
        let plot: BoardBlock?
        var equation = ""
        var table: [[String]]?
        var saved = false
        var originalPage: LiveDraftPage?
        var draftPage: LiveDraftPage?
        var restored = false
        var entry: LiveDraftPage.Entry { .init(id:id,date:.now,text:text,equation:equation,table:table) }
    }

    var active = false
    var phase = LivePhase.idle
    var caption = "" {
        didSet { captionScope = nil }
    }
    private var captionScope: TutorCanvasShortcutScope?
    var transcript = ""
    private(set) var samples = [Double]()
    var level: Double { samples.last ?? 0 }
    func meter(_ input:Double) {
        let weight = input > level ? 0.8 : 0.42
        let next = level + weight * (min(1,max(0,input)) - level)
        samples = Array(samples.suffix(6)) + [next]
    }
    var settling = false
    var handsFree = UserDefaults.standard.bool(forKey:"live.handsFree") {
        didSet {
            UserDefaults.standard.set(handsFree,forKey:"live.handsFree")
            if !handsFree { stopMonitoring() }
        }
    }
    static var hasHeadset: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy { [.headphones,.bluetoothHFP,.bluetoothA2DP,.bluetoothLE].contains($0.portType) }
    }
    var voiceOverride: LiveNarration?
    var narration: LiveNarration { voiceOverride ?? .preference }
    var listeningLocale: Locale? {
        if let voiceOverride, (UserDefaults.standard.string(forKey:LiveNarration.inputKey) ?? "automatic") == "automatic" {
            return Locale(identifier:voiceOverride.locale)
        }
        return LiveNarration.inputLocale
    }
    var monitoring = false
    var systemVoice = false
    @ObservationIgnored private let monitor = TutorDictation()
    @ObservationIgnored private var monitorID = UUID()
    func stopMonitoring() {
        monitorID = UUID()
        if monitor.active { monitor.cancel() }
        monitoring = false
    }

    func monitorSpeech(_ sentence:String) {
        guard handsFree, wantsVoice, let voice, active, !keyboard, !paused,
              Self.hasHeadset, !input.active, !monitor.active, speech.current != nil else { return }
        let token = UUID()
        monitorID = token
        monitor.begin(voice,liveLocale:listeningLocale,requireHeadset:true,started:{ [weak self] in
            guard let self, token == self.monitorID else { return }
            self.monitoring = true
        },partial:{ [weak self] words in
            guard let self, self.monitorID == token, self.monitoring, !self.paused, Self.hasHeadset,
                  self.speech.current != nil, Self.interruption(words,echo:sentence) else { return }
            // The monitor only recognizes a stop command. Never send its audio or text as a question.
            self.microphone()
        },completion:{ [weak self] _ in
            if self?.monitorID == token { self?.stopMonitoring() }
        },failed:{ [weak self] _ in
            if self?.monitorID == token { self?.stopMonitoring() }
        })
    }

    static func interruption(_ words:String,echo:String) -> Bool {
        let key = LiveIntent.compact(words)
        return ["等一下","等陣","等一等","停一下","先停","暂停","暫停","等等","wait","holdon","stop","pause"]
            .contains { key.hasPrefix($0) && !LiveIntent.compact(echo).contains($0) }
    }
    var origin: CGPoint?
    var turn: Turn?
    var keyboard = false
    var draft = ""
    var spoken = UserDefaults.standard.bool(forKey:"live.spoken")
    var online = UserDefaults.standard.object(forKey:"live.online") as? Bool ?? true
    var checkpoints = [Checkpoint]()
    var streaming: Checkpoint?
    var observation: String?
    var batches = [Batch]()
    var detail: Detail?
    var pickRegion: String?
    var practice = false
    var includeNext = false
    var continuationQuestion: String?
    var continuationBase: String?
    var continuationRevision: Int?
    var proposals: [LiveCategory] = []
    var applied: [LiveCategory] = []
    var memos: [Memo] = []
    var pinDraft: UUID?
    var discardDraft: UUID?
    var partialPins = Set<UUID>()
    var pinnedReceipts = [UUID:[TutorWritingReceipt]]()
    var selectedMemo: UUID?
    var currentMemo: Memo? { memos.first { $0.id == selectedMemo } ?? memos.last }
    var unprotectedMemos:[Memo] { memos.filter { !$0.saved && $0.draftPage == nil } }
    var closeWarning = false

    // Only unsaved model-produced notes are held in this window's memory.
    // Never keep the turn, audio, a writing receipt or a prior permission.
    private struct BackgroundMemoRecovery {
        let scope: TutorCanvasShortcutScope
        let memos: [Memo]
        let selected: UUID?
        let uncertainWrites: Set<UUID>
    }
    private(set) var uncertainRecoveredMemoIDs = Set<UUID>()
    private var backgroundMemoRecovery: BackgroundMemoRecovery?

    func hasBackgroundMemoRecovery(for owner: TutorCanvasShortcutScope) -> Bool {
        backgroundMemoRecovery?.scope == owner
    }

    func invalidateBackgroundMemoRecovery(unless owner: TutorCanvasShortcutScope?) {
        if backgroundMemoRecovery?.scope != owner { backgroundMemoRecovery = nil }
    }

    func suspendForBackground(ownedBy owner: TutorCanvasShortcutScope?) {
        // A second background transition while the recovery offer is visible
        // must neither delete it nor carry it to a different editor.
        let retained: BackgroundMemoRecovery?
        if let owner, active, scope == owner, !unprotectedMemos.isEmpty {
            let notes = unprotectedMemos
            // When a page insertion or write already began, the old live
            // receipts must not authorize a new write after backgrounding.
            let seen = Set(receipts.flatMap(\.ids).compactMap { UUID(uuidString:$0) })
                .union(partialPins).union(pinnedReceipts.keys).union(uncertainRecoveredMemoIDs)
            retained = .init(scope:owner,memos:notes,selected:selectedMemo,
                             uncertainWrites:seen.intersection(notes.map(\.id)))
        } else if let owner, !active, backgroundMemoRecovery?.scope == owner {
            retained = backgroundMemoRecovery
        } else { retained = nil }
        end()
        backgroundMemoRecovery = retained
    }

    @discardableResult func recoverBackgroundMemos(ownedBy owner:TutorCanvasShortcutScope,voice:RecordingSession) -> Bool {
        guard !active, let recovery = backgroundMemoRecovery, recovery.scope == owner else { return false }
        end()
        attach(to:owner,voice:voice)
        // Reopening notes is a local action, not an instruction to listen or
        // continue the previous model response. The normal mic remains explicit.
        wantsVoice = false
        keyboard = false
        active = true
        phase = .paused
        origin = nil
        memos = recovery.memos.map { memo in
            var note = memo
            note.restored = true
            return note
        }
        selectedMemo = memos.first { $0.id == recovery.selected }?.id ?? memos.last?.id
        uncertainRecoveredMemoIDs = recovery.uncertainWrites
        memoOpen = true
        return true
    }

    func discard(_ memo:Memo) throws {
        // Selection and confirmation closures can hold the value from before it was staged.
        guard let i = memos.firstIndex(where:{ $0.id == memo.id }) else { return }
        try memos[i].draftPage?.remove(memo.id)
        memos.remove(at:i)
        uncertainRecoveredMemoIDs.remove(memo.id)
        if selectedMemo == memo.id { selectedMemo = memos.last?.id }
        if memos.isEmpty { memoOpen = false }
    }
    func stage(_ memo:Memo,on page:LiveDraftPage) {
        var copy = memo
        copy.originalPage = page
        do { try page.save(memo.entry); copy.draftPage = page }
        catch { copy.draftPage = nil }
        memos.append(copy)
        selectedMemo = memo.id
        memoOpen = true
    }
    var memoOpen = false
    @ObservationIgnored var managedCalls = [Date]()
    var receipts: [TutorWritingReceipt] = []
    @ObservationIgnored var paperInk = [String:LivePaperInk]()
    var sheets: [UUID] = []
    var candidates: [UUID] = []
    var candidateIndex = 0
    var choiceGroupIndex = 0
    var choices: [LiveBookChoice] = []
    var choosingBook = false
    var awaitingExam = false
    struct Destination: Equatable {
        let book: UUID
        let question: String
    }
    var requestedLesson: String?
    var destination: Destination?
    var lastOpened: UUID?
    var pendingAttachment: LiveBookChoice?

    func resetChoices() {
        requestedLesson = nil
        replaceBookChoices([])
        choosingBook = false
        awaitingExam = false
    }
    var retry: String?
    var permission: String?
    var readingLabel: String?
    var pendingExpansion = false
    var screenOnly = false
    private var conversationSource: String?
    var accessKey: String?

    // A new revision needs fresh permission, but a follow-up about the same
    // page should still refer to the explanation we just wrote there.
    func prepareReading(source: String, revision: Int?) -> String {
        if conversationSource != source {
            previous = []
            accessKey = nil
            conversationSource = source
            checkpoints = []
        }
        return source + (revision.map { "|\($0)" } ?? "")
    }

    var pendingKey: String?
    var paused = false {
        didSet { playback.setPaused(paused); if paused { stopMonitoring() } }
    }
    var history: [String] = []
    var showingHistory = false
    var resumeAfterHistory = false
    private(set) var captionReader: LiveCaptionReading?

    var canDisplayCaptionReader: Bool {
        active && scope != nil && permission == nil && proposals.isEmpty && !choosingBook && !showingHistory
    }

    var canOfferFullCaption: Bool {
        canDisplayCaptionReader && captionScope == scope && transcript.isEmpty && LiveCaptionReading.isTruncated(caption)
    }

    func publishNarratedCaption(_ words: String) {
        // Only the existing narration path publishes complete, readable
        // captions. Progress messages and errors still write caption directly.
        caption = words
        captionScope = scope
    }

    func openCaptionReader(in expectedScope: TutorCanvasShortcutScope, words: String,
                           ownedBy owner: @MainActor (TutorCanvasShortcutScope) -> Bool) {
        // A planned book switch briefly retains the previous compact caption.
        // Do not offer its complete contents from the new scope. Check the
        // actual desk too, even before the session receives its onChange.
        guard captionReader == nil, canOfferFullCaption, scope == expectedScope,
              caption == words, owner(expectedScope) else { return }
        captionReader = .init(scope: expectedScope, words: words)
    }

    func visibleCaption(in offered: LiveCaptionReading,
                        ownedBy owner: @MainActor (TutorCanvasShortcutScope) -> Bool) -> String? {
        guard canDisplayCaptionReader, scope == offered.scope, captionReader?.id == offered.id,
              owner(offered.scope) else { return nil }
        return offered.words
    }

    /// A native sheet binding may outlive its own presentation. Freeze that
    /// ID in the binding, and never read or dismiss a replacement reader.
    func presentedCaptionReader(id: UUID?) -> LiveCaptionReading? {
        guard let id, captionReader?.id == id else { return nil }
        return captionReader
    }

    func dismissPresentedCaptionReader(id: UUID?) {
        guard let id else { return }
        closeCaptionReader(id: id)
    }

    func closeCaptionReader(id: UUID? = nil) {
        guard id == nil || captionReader?.id == id else { return }
        captionReader = nil
    }

    var canContinue: Bool { !checkpoints.isEmpty && turn == nil && permission == nil && !showingHistory }
    var displayedPhase: LivePhase { paused ? .paused : phase }

    func microphone() {
        guard active, permission == nil, proposals.isEmpty else { return }
        switch phase.press {
        case .wait: return
        case .finish: finishListening()
        case .speak:
            practice = false
            interrupt()
            wantsVoice = true
            keyboard = false
            listen()
        }
    }

    private func finishListening() {
        guard phase == .listening, input.listening else { return }
        BoardSignposts.work.emitEvent("Live end of input")
        phase = .finalizing
        samples.removeAll()
        input.finish()
    }
    var pendingView: CGRect?
    var pendingRevision: Int?
    var pendingPage: Int?
    @ObservationIgnored var previous: [[String:String]] = []
    var scope: TutorCanvasShortcutScope?
    @ObservationIgnored var plannedBook: UUID?
    @ObservationIgnored var wantsVoice = true
    @ObservationIgnored let speech = TutorSpeech()
    @ObservationIgnored let input = TutorDictation()
    @ObservationIgnored private var gate = LiveGate()
    @ObservationIgnored private var audioID = UUID()
    @ObservationIgnored private weak var voice: RecordingSession?
    @ObservationIgnored private var continuation: Task<Void,Never>?
    @ObservationIgnored var playback = TutorWritingPlayback()

    var hasWriting: Bool { memos.contains { !$0.restored } || !receipts.isEmpty || !sheets.isEmpty }

    func attach(to next: TutorCanvasShortcutScope, voice: RecordingSession) {
        if let scope, scope != next {
            let ownSwitch = scope.workspace == next.workspace && scope.generation == next.generation &&
                            plannedBook == next.book
            guard ownSwitch else { end(); return }
            plannedBook = nil
            turn = nil
            clearPaper()
            history = []
            showingHistory = false
            closeCaptionReader()
            previous = []
            retry = nil
            accessKey = nil; pendingKey = nil
            readingLabel = nil
            screenOnly = false
            pendingExpansion = false
            self.scope = next
            self.voice = voice
            resumeSoon()
            return
        }
        self.scope = next
        self.voice = voice
    }

    func begin(at point: CGPoint?, voice: RecordingSession, scope: TutorCanvasShortcutScope, typing: Bool = false) {
        end()
        attach(to:scope,voice:voice)
        wantsVoice = !typing
        keyboard = typing
        origin = point
        active = true
        if typing { phase = .idle }
        else { listen() }
    }

    func listen() {
        guard active, let voice, !practice, !keyboard, turn == nil, !paused, !showingHistory,
              permission == nil, proposals.isEmpty, !input.active else { return }
        continuation?.cancel()
        stopMonitoring()
        speech.stop()
        input.cancel()
        let id = UUID()
        audioID = id
        samples.removeAll()
        gate = LiveGate()
        transcript = ""
        phase = .preparing
        if history.isEmpty { caption = "" }
        input.begin(voice,liveLocale:listeningLocale, started: { [weak self] in
            guard let self, self.audioID == id, self.active, self.phase == .preparing else { return }
            self.phase = .listening
            self.settling = false
            if self.history.isEmpty { self.caption = "" }
        }, liveMeter:{ [weak self] time,level in
            guard let self, self.audioID == id, self.input.listening else { return }
            self.meter(Double(level)/170)
            let done = self.gate.sample(level,at:time)
            self.settling = self.gate.settling
            if done || time >= 60 { self.finishListening() }
        }, preparation:{ [weak self] progress in
            guard let self, self.audioID == id else { return }
            self.caption = progress
        }, partial:{ [weak self] words in
            guard let self, self.audioID == id else { return }
            guard words != self.transcript else { return }
            self.transcript = words
            if !words.tutorTrim.isEmpty { self.gate.transcribed(words) }
        }, completion:{ [weak self] words in
            guard let self, self.audioID == id else { return }
            BoardSignposts.work.emitEvent("Live transcript ready")
            self.submit(words)
        }, failed:{ [weak self] error in
            guard let self, self.audioID == id else { return }
            self.transcript = ""
            self.caption = error
            self.phase = .paused
            self.samples.removeAll()
        })
    }

    func interrupt() {
        guard active else { return }
        continuation?.cancel()
        resumeAfterHistory = false
        closeCaptionReader()
        transcript = ""
        audioID = UUID()
        stopMonitoring()
        input.cancel()
        if var pending = streaming {
            if let line = observation, caption == line,
               phase == .answering || (phase == .speaking && speech.current == nil) {
                finishStep(line,question:pending.question)
                pending.deliveredObservation = line
            }
            checkpoints = Array(checkpoints.suffix(2)) + [pending]
            streaming = nil
            observation = nil
        } else if phase == .speaking, let last = checkpoints.last, var first = last.remaining.first,
           caption == first.say {
            let i = checkpoints.count-1
            let delivered = speech.deliveredParts
            if speech.current == nil {
                finishStep(first.say,question:last.question)
                checkpoints[i].spoken = true
            } else if !delivered.isEmpty {
                let clauses = narration.resolved(first.say).clauses(first.say)
                if clauses.starts(with:delivered) {
                    finishStep(delivered.joined(separator:" "),question:last.question)
                    first.say = clauses.dropFirst(delivered.count).joined(separator:" ")
                    checkpoints[i].remaining[0] = first
                    checkpoints[i].spoken = first.say.isEmpty
                }
            }
        }
        speech.stop()
        playback.clear()
        turn = nil
        permission = nil
        samples.removeAll()
        paused = false
        phase = .paused
    }

    func submit(_ words: String, pin: UUID? = nil) {
        guard active, !words.tutorTrim.isEmpty else { return }
        interrupt()
        proposals = []
        retry = nil
        keyboard = false
        draft = ""
        practice = false
        pickRegion = nil
        transcript = words
        caption = ""
        phase = .working
        turn = Turn(text:words.tutorTrim,pinID:pin)
    }

    func clearPaper() {
        streaming = nil
        observation = nil
        checkpoints = []
        batches = []
        detail = nil
        pickRegion = nil
        practice = false
        includeNext = false
        continuationQuestion = nil
        memos = []
        uncertainRecoveredMemoIDs = []
        pinnedReceipts = [:]
        partialPins = []
        selectedMemo = nil
        pinDraft = nil
        discardDraft = nil
        closeWarning = false
        memoOpen = false
        receipts = []
        paperInk = [:]
        sheets = []
    }

    func end() {
        backgroundMemoRecovery = nil
        interrupt()
        scope = nil
        plannedBook = nil
        voice = nil
        active = false
        history = []
        showingHistory = false
        closeCaptionReader()
        previous = []
        resetChoices()
        readingLabel = nil
        screenOnly = false
        pendingExpansion = false
        destination = nil
        voiceOverride = nil
        lastOpened = nil
        pendingAttachment = nil
        proposals = []
        applied = []
        accessKey = nil; pendingKey = nil
        pendingView = nil; pendingRevision = nil; pendingPage = nil
        conversationSource = nil
        retry = nil
        draft = ""
        transcript = ""
        caption = ""
        clearPaper()
    }

    func narrate(_ value: String) {
        phase = spoken && !value.isEmpty ? .speaking : .answering
        if !value.isEmpty && value != history.last { history.append(value) }
        publishNarratedCaption(value)
        transcript = ""
        if spoken, !value.isEmpty {
            systemVoice = false
            samples.removeAll()
            speech.onMeter = { [weak self] value in
                guard let self, self.phase == .speaking else { return }
                if let value { self.meter(value) } else { self.samples.removeAll() }
            }
            speech.onFinished = { [weak self] in
                self?.samples.removeAll()
                self?.stopMonitoring()
            }
            speech.onSystemVoice = { [weak self] in
                self?.samples.removeAll()
                self?.systemVoice = true
            }
            speech.read(value,id:UUID(),live:narration)
            monitorSpeech(value)
        }
    }

    func waitForVoice() async throws {
        while speech.current != nil || paused { try await Task.sleep(for:.milliseconds(45)) }
        try Task.checkCancellation()
        stopMonitoring()
    }

    func resumeSoon() {
        continuation?.cancel()
        continuation = Task { [weak self] in
            do {
                try await self?.waitForVoice()
                guard let self, self.active, self.destination == nil, self.turn == nil, !self.practice, !self.keyboard, !self.paused else { return }
                guard !self.showingHistory, self.permission == nil, self.proposals.isEmpty else { return }
                if self.wantsVoice { self.listen() }
                else { self.phase = .idle; self.keyboard = true }
            } catch {}
        }
    }
}

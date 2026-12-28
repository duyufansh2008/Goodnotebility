import SwiftUI
import Observation
import AVFoundation

struct LiveWindow<Content: View>: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var session = LiveSession()
    @ViewBuilder let content: () -> Content
    @Environment(\.scenePhase) private var phase

    var body: some View {
        content()
            .environment(session)
            .onChange(of:account.workspaceLocked || !library.workspaceIsReadable) { _, locked in if locked { session.end() } }
            .onChange(of:account.generation) { _,_ in session.end() }
            .onChange(of:library.workspace) { _,_ in session.end() }
            .onChange(of:phase) { _, next in
                if next == .background { session.end() }
                else if next == .inactive && (session.input.listening || session.phase == .finalizing || session.turn != nil || session.speech.current != nil) { session.interrupt() }
            }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in session.end() }
            .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { notice in
                if (notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                    session.interrupt()
                }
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

    mutating func transcribed(_ text: String = "") {
        latestWords = latestSample
        let words = text.tutorTrim
        unfinished = ["因为", "所以", "然后", "还有", "如果", "但是", "以及", "比如", "等一下", "，", ","]
            .contains(where: words.hasSuffix)
    }

    mutating func sample(_ level: UInt8, at time: Double) -> Bool {
        latestSample = time
        let value = Double(level)
        if value > min(130,max(42,noise*1.7)) {
            if began == nil { began = time }
            lastSpeech = time
        } else { noise = 0.93*noise + 0.07*value }
        if let lastSpeech, let began, lastSpeech-began > 0.12 {
            // A new partial may arrive after a pause in the meter. Let the
            // recognizer settle before closing the stream on a short breath.
            return time-lastSpeech > (unfinished ? 2.3 : 1.05) && time-(latestWords ?? 0) > 0.65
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
        let id = UUID()
        let text: String
        let plot: BoardBlock?
        var equation = ""
        var table: [[String]]?
        var saved = false
    }

    var active = false
    var phase = LivePhase.idle
    var caption = ""
    var transcript = ""
    var level: Double = 0
    var origin: CGPoint?
    var turn: Turn?
    var keyboard = false
    var draft = ""
    var spoken = UserDefaults.standard.bool(forKey:"live.spoken")
    var online = UserDefaults.standard.object(forKey:"live.online") as? Bool ?? true
    var proposals: [LiveCategory] = []
    var applied: [LiveCategory] = []
    var memos: [Memo] = []
    var memoOpen = false
    @ObservationIgnored var managedCalls = [Date]()
    var receipts: [TutorWritingReceipt] = []
    @ObservationIgnored var paperInk = [String:LivePaperInk]()
    var sheets: [UUID] = []
    var candidates: [UUID] = []
    var candidateIndex = 0
    var choices: [LiveBookChoice] = []
    var choosingBook = false
    var awaitingExam = false
    var lastOpened: UUID?
    var pendingAttachment: LiveBookChoice?

    func resetChoices() {
        choices = []
        candidates = []
        candidateIndex = 0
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
        }
        return source + (revision.map { "|\($0)" } ?? "")
    }

    var pendingKey: String?
    var paused = false {
        didSet { playback.setPaused(paused) }
    }
    var history: [String] = []
    var showingHistory = false
    var resumeAfterHistory = false

    var displayedPhase: LivePhase { paused ? .paused : phase }

    func microphone() {
        guard active, permission == nil, proposals.isEmpty else { return }
        switch phase.press {
        case .wait: return
        case .finish: finishListening()
        case .speak:
            interrupt()
            wantsVoice = true
            keyboard = false
            listen()
        }
    }

    private func finishListening() {
        guard phase == .listening, input.listening else { return }
        phase = .finalizing
        level = 0
        input.finish()
    }
    var pendingView: CGRect?
    var pendingRevision: Int?
    var pendingPage: Int?
    @ObservationIgnored var previous: [[String:String]] = []
    @ObservationIgnored var scope: TutorCanvasShortcutScope?
    @ObservationIgnored var plannedBook: UUID?
    @ObservationIgnored var wantsVoice = true
    @ObservationIgnored let speech = TutorSpeech()
    @ObservationIgnored let input = TutorDictation()
    @ObservationIgnored private var gate = LiveGate()
    @ObservationIgnored private var audioID = UUID()
    @ObservationIgnored private weak var voice: RecordingSession?
    @ObservationIgnored private var continuation: Task<Void,Never>?
    @ObservationIgnored var playback = TutorWritingPlayback()

    var hasWriting: Bool { !memos.isEmpty || !receipts.isEmpty || !sheets.isEmpty }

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
        guard active, let voice, !keyboard, turn == nil, !paused, !showingHistory,
              permission == nil, proposals.isEmpty, !input.active else { return }
        continuation?.cancel()
        speech.stop()
        input.cancel()
        let id = UUID()
        audioID = id
        level = 0
        gate = LiveGate()
        transcript = ""
        phase = .preparing
        if history.isEmpty { caption = "" }
        input.begin(voice, started: { [weak self] in
            guard let self, self.audioID == id, self.active, self.phase == .preparing else { return }
            self.phase = .listening
        }, liveMeter:{ [weak self] time,level in
            guard let self, self.audioID == id, self.input.listening else { return }
            self.level = 0.62*self.level + 0.38*min(1,Double(level)/170)
            if self.gate.sample(level,at:time) || time >= 60 { self.finishListening() }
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
            self.submit(words)
        }, failed:{ [weak self] error in
            guard let self, self.audioID == id else { return }
            self.transcript = ""
            self.caption = error
            self.phase = .paused
            self.level = 0
        })
    }

    func interrupt() {
        guard active else { return }
        continuation?.cancel()
        resumeAfterHistory = false
        transcript = ""
        audioID = UUID()
        input.cancel()
        speech.stop()
        playback.clear()
        turn = nil
        permission = nil
        level = 0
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
        transcript = words
        caption = ""
        phase = .working
        turn = Turn(text:words.tutorTrim,pinID:pin)
    }

    func clearPaper() {
        memos = []
        memoOpen = false
        receipts = []
        paperInk = [:]
        sheets = []
    }

    func end() {
        interrupt()
        scope = nil
        plannedBook = nil
        voice = nil
        active = false
        history = []
        showingHistory = false
        previous = []
        resetChoices()
        readingLabel = nil
        screenOnly = false
        pendingExpansion = false
        lastOpened = nil
        pendingAttachment = nil
        proposals = []
        applied = []
        accessKey = nil; pendingKey = nil
        retry = nil
        draft = ""
        transcript = ""
        caption = ""
        clearPaper()
    }

    func narrate(_ value: String) {
        phase = spoken && !value.isEmpty ? .speaking : .answering
        if !value.isEmpty && value != history.last { history.append(value) }
        caption = value
        transcript = ""
        if spoken, !value.isEmpty { speech.read(value,id:UUID(),live:.preference) }
    }

    func waitForVoice() async throws {
        while speech.current != nil || paused { try await Task.sleep(for:.milliseconds(70)) }
        try Task.checkCancellation()
    }

    func resumeSoon() {
        continuation?.cancel()
        continuation = Task { [weak self] in
            do {
                try await self?.waitForVoice()
                guard let self, self.active, self.turn == nil, !self.keyboard, !self.paused else { return }
                guard !self.showingHistory, self.permission == nil, self.proposals.isEmpty else { return }
                if self.wantsVoice { self.listen() }
                else { self.phase = .idle; self.keyboard = true }
            } catch {}
        }
    }
}

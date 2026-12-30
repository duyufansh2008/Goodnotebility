import Foundation

// One temporary Files selection owned by a single mounted shelf. The
// retry receipt contains no selected source URL, file name, bookmark or prepared board.
struct ShelfPDFCreationSession {
    struct Context: Equatable {
        let scope: ShelfNavigation.Scope
        let directory: URL
        let current: UUID
        let filter: String?
        let category: String?
        let navigationEpoch: UInt64

        init(scope: ShelfNavigation.Scope, directory: URL, current: UUID,
             filter: String?, category: String?, navigationEpoch: UInt64 = 0) {
            self.scope = scope
            self.directory = directory
            self.current = current
            self.filter = filter
            self.category = category
            self.navigationEpoch = navigationEpoch
        }
    }

    struct Picker: Identifiable {
        let id = UUID()
        let context: Context
    }

    struct Selection {
        let picker: Picker
        let source: URL
        var id: UUID { picker.id }
        var context: Context { picker.context }
    }

    struct RetryNotice: Identifiable, Equatable {
        let id = UUID()
        let context: Context
    }

    private enum Stage {
        case idle
        // A requested sheet may be revoked before SwiftUI mounts it at all.
        // Once the presentation is acknowledged, reserve its identity until
        // onDismiss; the binding may go nil before the delegate reports its URL.
        case picking(Picker, shown: Bool, presented: Bool, accepted: Selection?)
        // Retire even a still-dismissing picker without retaining its URL.
        case retiringPicker(UUID)
        case ready(Selection)
        case preparing(Selection)
    }

    private var stage: Stage = .idle
    private var retry: RetryNotice?
    private var sceneActive = true

    init() {}

    var picker: Picker? {
        if case let .picking(picker, shown, _, _) = stage, shown { return picker }
        return nil
    }

    // A binding captured before a presentation, or by an older sheet,
    // must not observe a new route through the shared State location.
    func presentedPicker(_ id: UUID?) -> Picker? {
        guard let id, let picker, picker.id == id else { return nil }
        return picker
    }

    var presentationID: UUID? {
        switch stage {
        case let .picking(picker, _, _, _): picker.id
        case let .retiringPicker(id): id
        default: nil
        }
    }

    var selection: Selection? {
        switch stage {
        case let .picking(_, _, _, accepted): accepted
        case let .ready(selection), let .preparing(selection): selection
        default: nil
        }
    }

    var preparationID: UUID? {
        guard sceneActive else { return nil }
        switch stage {
        case let .ready(selection), let .preparing(selection): return selection.id
        default: return nil
        }
    }

    var canOpenPicker: Bool {
        if sceneActive, case .idle = stage { return true }
        return false
    }

    private var activeContext: Context? {
        switch stage {
        case let .picking(picker, _, _, _): picker.context
        case let .ready(selection), let .preparing(selection): selection.context
        default: nil
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // Only the isolated UI fixture uses this. Construct the warning with
    // no source URL, open picker, pending read, or commit capability.
    mutating func installInterruptedReceiptForUITest(_ context: Context) -> Bool {
        guard canOpenPicker, selection == nil, retry == nil else { return false }
        retry = RetryNotice(context: context)
        return true
    }
    #endif

    func retryNotice(in context: Context?) -> RetryNotice? {
        guard let context, retry?.context == context else { return nil }
        return retry
    }

    mutating func dismissRetry(_ id: UUID, current: Context?) {
        guard retryNotice(in: current)?.id == id else { return }
        retry = nil
    }

    @discardableResult
    mutating func startPicker(context: Context, retryID: UUID? = nil) -> Picker? {
        guard canOpenPicker else { return nil }
        if let retryID, retryNotice(in: context)?.id != retryID { return nil }
        let request = Picker(context: context)
        retry = nil
        stage = .picking(request, shown: true, presented: false, accepted: nil)
        return request
    }

    func ownsPickerPresentation(_ id: UUID) -> Bool {
        guard case let .picking(picker, _, _, _) = stage else { return false }
        return picker.id == id
    }

    // Called by the actually mounted sheet content, never by a timer or
    // mere request. Delayed view callbacks must not adopt a later picker.
    mutating func pickerAppeared(_ id: UUID) {
        guard case let .picking(picker, shown, presented, accepted) = stage,
              picker.id == id, !presented else { return }
        stage = .picking(picker, shown: shown, presented: true, accepted: accepted)
    }

    // A system nil setter acknowledges a real presentation/dismissal. It
    // may precede the UIKit delegate, so keep its ID until onDismiss.
    mutating func hidePicker(_ id: UUID) {
        guard case let .picking(picker, _, _, accepted) = stage, picker.id == id else { return }
        stage = .picking(picker, shown: false, presented: true, accepted: accepted)
    }

    @discardableResult
    mutating func receive(_ source: URL?, pickerID: UUID, current: Context?) -> Bool {
        guard case let .picking(picker, _, _, accepted) = stage, picker.id == pickerID,
              accepted == nil, current == picker.context else { return false }
        guard let source else {
            stage = .retiringPicker(pickerID) // Explicit Files cancellation.
            return true
        }
        // The actual native delegate itself proves the picker was presented,
        // including a callback delivered just before its onAppear observer.
        stage = .picking(picker, shown: false, presented: true,
                         accepted: Selection(picker: picker, source: source))
        return true
    }

    mutating func pickerDismissed(_ id: UUID) {
        switch stage {
        case let .picking(picker, _, _, accepted) where picker.id == id:
            if let accepted { stage = .ready(accepted) }
            else { stage = .idle }
        case let .retiringPicker(pickerID) where pickerID == id:
            stage = .idle
        default: break
        }
    }

    // .task's ID stays stable while the single admitted read is prepared.
    mutating func beginPreparation(_ id: UUID, current: Context?) -> Selection? {
        guard sceneActive, case let .ready(selection) = stage, selection.id == id,
              current == selection.context else { return nil }
        stage = .preparing(selection)
        return selection
    }

    func ownsPreparation(_ id: UUID, current: Context?) -> Bool {
        guard sceneActive, case let .preparing(selection) = stage else { return false }
        return id == selection.id && current == selection.context
    }

    // Consume before invoking the existing synchronous create/save path.
    // No await or reuse of the source permission is allowed after consumption.
    mutating func consumeCommit(_ id: UUID, current: Context?) -> Bool {
        guard ownsPreparation(id, current: current) else { return false }
        stage = .idle
        retry = nil
        return true
    }

    mutating func finishFailure(_ id: UUID, current: Context?) -> Bool {
        // Failure can retire only its own live preparation even if an
        // inactivity notification is arriving. Unlike commit it grants
        // no permission and never consumes a different source.
        guard case let .preparing(selection) = stage, id == selection.id,
              current == selection.context else { return false }
        stage = .idle
        retry = nil
        return true
    }

    private mutating func retireActive() {
        switch stage {
        case let .picking(picker, _, presented, _) where presented:
            stage = .retiringPicker(picker.id)
        case .retiringPicker:
            // Keep the old acknowledged sheet until its matching callback.
            break
        default:
            // SwiftUI might never mount a revoked request. There is no
            // actual dismissal to await, and no source permission to retain.
            stage = .idle
        }
    }

    // Used both for user cancellation and loss of identity/protected data.
    // Keep only the opaque ID required to receive a closing sheet callback.
    mutating func invalidate() {
        retireActive()
        retry = nil
    }

    mutating func contextChanged(_ context: Context?) {
        if let activeContext, activeContext != context { invalidate() }
        if let receipt = retry, receipt.context != context { retry = nil }
    }

    // ObservableObject publishes each actual notebook change before a
    // view render. Do not allow A→B→A to revive the old selection or receipt.
    func currentBookInvalidationRequired(_ id: UUID, directory: URL) -> Bool {
        if let activeContext, activeContext.current != id || activeContext.directory != directory { return true }
        if let receipt = retry, receipt.context.current != id || receipt.context.directory != directory { return true }
        return false
    }

    mutating func currentBookChanged(_ id: UUID, directory: URL) {
        if let activeContext, activeContext.current != id || activeContext.directory != directory { invalidate() }
        if let receipt = retry, receipt.context.current != id || receipt.context.directory != directory { retry = nil }
    }

    private mutating func interruptSelection() {
        if let context = selection?.context {
            retry = RetryNotice(context: context)
        }
        retireActive()
    }

    // A Files sheet may itself briefly make the scene inactive. An unstarted
    // selection can wait through that transition only in its same workspace.
    // A real background transition always retires the file selection.
    mutating func sceneBecameActive(current: Context?) {
        contextChanged(current)
        sceneActive = true
    }

    mutating func sceneBecameInactive(current: Context?) {
        sceneActive = false
        contextChanged(current)
        if case .preparing = stage { interruptSelection() }
    }

    mutating func sceneEnteredBackground(current: Context?) {
        sceneActive = false
        contextChanged(current)
        interruptSelection()
    }

    // View/task cancellation may be delivered after scene retirement. An
    // old task must never clear or create a new request or retry receipt.
    mutating func preparationCancelled(_ id: UUID, current: Context?) {
        guard case let .preparing(selection) = stage, selection.id == id else { return }
        guard current == selection.context else { invalidate(); return }
        interruptSelection()
    }
}

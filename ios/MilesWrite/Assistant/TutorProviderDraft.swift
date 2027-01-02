import Foundation

/// The form may inspect a custom endpoint without changing the active question route.
/// Selecting the on-device provider remains an immediate privacy-preserving action.
@MainActor
struct TutorProviderDraft {
    let scope: String
    private(set) var selected: TutorModelChoice
    private(set) var active: TutorModelChoice
    private var revision: String?

    init(scope: String, defaults: UserDefaults = .standard) {
        self.scope = scope
        active = TutorModelChoice.read(scope, defaults: defaults)
        selected = active
        revision = TutorModelChoice.revision(scope, defaults: defaults)
    }

    var pendingCustom: Bool { selected == .custom && active != .custom }

    func isCurrent(in scope: String, defaults: UserDefaults = .standard) -> Bool {
        scope == self.scope && active == TutorModelChoice.read(scope, defaults: defaults) &&
        revision == TutorModelChoice.revision(scope, defaults: defaults)
    }

    func mayEnableWeb(in scope: String, defaults: UserDefaults = .standard) -> Bool {
        isCurrent(in: scope, defaults: defaults) && !pendingCustom
    }

    mutating func choose(_ next: TutorModelChoice, in scope: String, defaults: UserDefaults = .standard) -> Bool {
        guard isCurrent(in: scope, defaults: defaults) else { return false }
        selected = next
        if next == .apple, active != .apple { commit(.apple, defaults: defaults) }
        return true
    }

    /// Success of a real save, or explicit confirmation of an already valid
    /// saved profile/managed route, must precede activating the remote route.
    mutating func activateCustom(in scope: String, defaults: UserDefaults = .standard,
                                 prepare: () throws -> Void) throws {
        guard selected == .custom, isCurrent(in: scope, defaults: defaults) else { throw CloudFailure.identity }
        try prepare()
        guard isCurrent(in: scope, defaults: defaults) else { throw CloudFailure.identity }
        if active != .custom { commit(.custom, defaults: defaults) }
    }

    private mutating func commit(_ next: TutorModelChoice, defaults: UserDefaults) {
        next.save(scope, defaults: defaults)
        active = next
        revision = TutorModelChoice.revision(scope, defaults: defaults)
    }
}

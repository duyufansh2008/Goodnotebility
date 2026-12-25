import CryptoKit
import Foundation

extension CloudAccount {
    enum SyncKind: String {
        case boards, settings
    }

    // A consent only belongs to this Google login and notebook. Signing in
    // again cannot resume upload of edits made under another user's session.
    static func consent(subject: String, expires: Int64, id: UUID) -> Data {
        Data(SHA256.hash(data: Data("\(subject):\(expires):\(id)".utf8)))
    }
}

// Resolve from the current account at the point of use. Do not hold a scope
// over an await or use a checkpoint path as proof of access to its workspace.
@MainActor
struct DriveSyncScope {
    let subject: String
    let sessionExpiry: Int64
    let stateDirectory: URL

    func syncKey(_ kind: CloudAccount.SyncKind) -> String {
        "Drive.sync." + kind.rawValue + "." + Library.key(subject)
    }

    func disableAutomaticSync(in defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: syncKey(.boards))
        defaults.set(false, forKey: syncKey(.settings))
    }

    func hasLegacyConsent(for id: UUID) -> Bool {
        sessionExpiry > 0 && UserDefaults.standard.data(forKey: consentKey(id)) == consent(for: id)
    }

    func exclusionKey(_ id: UUID) -> String {
        "Drive.deleted." + Library.key(subject) + "." + id.uuidString
    }

    // A prior one-way backup opt-in is not approval to install remote edits.
    func consentKey(_ id: UUID) -> String { "Drive.bidirectional." + id.uuidString }
    func consent(for id: UUID) -> Data { CloudAccount.consent(subject: subject, expires: sessionExpiry, id: id) }

    func checkpointURL(for id: UUID) -> URL {
        let identity = Library.key(subject)
        return stateDirectory.appending(path: "Drive-\(identity)-\(id).plist")
    }

    var guestHintKey: String { "GuestCopy.hint." + Library.key(subject) }
    var preferenceKey: String { "Drive.settings.snapshot." + Library.key(subject) }
}

import Foundation
import GoogleSignIn
import UIKit

/// The SDK owns its Keychain login. This receipt holds no OAuth tokens and grants no server role.
struct NativeGoogle: Codable {
    let workspace: String
    let session: Int64
    var drive = false
    var notes = false
    static let appData = "https://www.googleapis.com/auth/drive.appdata"
    static let readOnly = "https://www.googleapis.com/auth/drive.readonly"
    private static let receipt = "Goodnotebility.google.ios.v1"

    static var saved: Self? {
        guard let data = UserDefaults.standard.data(forKey: receipt) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func persist() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.receipt)
    }

    @MainActor static func clear() {
        UserDefaults.standard.removeObject(forKey: receipt)
        GIDSignIn.sharedInstance.signOut()
    }

    @MainActor static func handle(_ url: URL) -> Bool {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
              url.scheme == id.components(separatedBy: ".").reversed().joined(separator: ".") else { return false }
        return GIDSignIn.sharedInstance.handle(url)
    }

    @MainActor static func identity(_ user: GIDGoogleUser) throws -> String {
        guard let id = user.userID, id != "admin",
              id.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil,
              let client = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
              user.configuration.clientID == client else { throw CloudFailure.identity }
        return id
    }

    @MainActor static func restore() async throws -> GIDGoogleUser {
        let google = GIDSignIn.sharedInstance
        if let user = google.currentUser { return try await user.refreshTokensIfNeeded() }
        return try await google.restorePreviousSignIn()
    }

    @MainActor static func authorize(owner: String, notes: Bool, presenting: UIViewController) async throws -> GIDGoogleUser {
        if owner.isEmpty {
            // Request identity first. Only the explicit sync/import actions add Drive scopes.
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenting)
            return result.user
        }
        let user = try await restore()
        guard try identity(user) == owner else { throw CloudFailure.identity }
        let scope = notes ? readOnly : appData
        if user.grantedScopes?.contains(scope) == true { return user }
        let result = try await user.addScopes([scope], presenting: presenting)
        guard result.user.grantedScopes?.contains(scope) == true,
              try identity(result.user) == owner else { throw CloudFailure.identity }
        return result.user
    }

    @MainActor func grant(owner: String, forNotes: Bool) async throws -> CloudDrive.Grant {
        guard workspace == Library.key(owner), forNotes ? notes : drive else { throw CloudFailure.identity }
        let user = try await Self.restore()
        guard try Self.identity(user) == owner,
              user.grantedScopes?.contains(forNotes ? Self.readOnly : Self.appData) == true,
              let expiry = user.accessToken.expirationDate, expiry > Date(),
              !user.accessToken.tokenString.isEmpty else { throw CloudFailure.identity }
        return CloudDrive.Grant(subject: owner, token: user.accessToken.tokenString,
                                expires: expiry.timeIntervalSince1970 * 1000)
    }
}

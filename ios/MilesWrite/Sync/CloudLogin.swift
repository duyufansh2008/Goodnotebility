import CryptoKit
import Foundation
import Security

struct CloudLogin: Sendable {
    let state: String
    let verifier: String
    static let endpoint = URL(string: "https://miles.bar/write/api/auth/google/ios")!

    private static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func secret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else {
            throw CloudFailure.invalid
        }
        return encode(Data(bytes))
    }

    init() throws {
        state = try Self.secret()
        verifier = try Self.secret()
    }

    var start: URL {
        let challenge = Self.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        return Self.endpoint.appending(queryItems: [
            URLQueryItem(name: "state", value: state), URLQueryItem(name: "challenge", value: challenge)
        ])
    }

    func exchange(_ callback: URL) throws -> [String: String] {
        let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        let query = parts?.queryItems ?? []
        guard callback.scheme == "mileswrite", callback.host == "oauth", callback.port == nil,
              callback.user == nil, callback.password == nil, callback.path == "/complete",
              callback.fragment == nil, query.count == 2,
              query.first(where: { $0.name == "state" })?.value == state,
              let code = query.first(where: { $0.name == "code" })?.value,
              code.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
            throw CloudFailure.service(String(localized: "Google 授权未完成，请重新登录", table: "Sync"))
        }
        return ["code": code, "state": state, "verifier": verifier]
    }

    // Decoded evidence only. CloudAccount alone can install it and advance
    // the account generation after matching the active Apple credential.
    struct Identity: Decodable {
        let subject: String?
        let role: String?
        let drive: Bool?
        let notability: Bool?
        let expires: Int64?

        func validatedSubject(appleSubject: String?) throws -> String {
            let next = subject ?? ""
            let appleOwner = appleSubject.map { $0 == next } ?? false
            guard appleOwner || next.isEmpty || next.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil else {
                throw CloudFailure.invalid
            }
            return next
        }
    }
}

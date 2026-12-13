import AuthenticationServices
import CryptoKit
import Security
import SwiftUI

enum CloudFailure: LocalizedError {
    case service(String), invalid, exceeded, identity
    var errorDescription: String? {
        switch self {
        case .service(let message): return message
        case .invalid: return "无法验证服务器响应"
        case .exceeded: return "资料超过本机处理范围，请在网页中分批导出"
        case .identity: return "账号已变更，请重新打开"
        }
    }
}

// Reject redirects on requests that can carry authenticated data.
final class CloudTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudLogin {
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
            throw CloudFailure.service("Google 授权未完成，请重新登录")
        }
        return ["code": code, "state": state, "verifier": verifier]
    }
}

@MainActor
final class CloudAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    private struct Identity: Decodable {
        var subject: String?
        var role: String?
        var drive: Bool?
    }
    @Published private(set) var subject = ""
    @Published private(set) var drive = false
    @Published private(set) var isAdmin = false
    @Published private(set) var working = false
    @Published var message = ""
    private var browser: ASWebAuthenticationSession?
    let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.timeoutIntervalForRequest = 95
        return URLSession(configuration: config, delegate: CloudTransport(), delegateQueue: nil)
    }()

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow ?? ASPresentationAnchor()
    }

    func request(_ path: String, method: String = "GET", body: [String: String]? = nil, payload: Data? = nil) async throws -> Data {
        guard let url = URL(string: "https://miles.bar/write/api/" + path),
              url.host == "miles.bar", url.path.hasPrefix("/write/api/") else { throw CloudFailure.invalid }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !subject.isEmpty { request.setValue(subject, forHTTPHeaderField: "X-Write-Subject") }
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        if let payload { request.httpBody = payload }
        if request.httpBody != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CloudFailure.invalid }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { clear() }
            let detail = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw CloudFailure.service(detail ?? "服务暂时不可用")
        }
        return data
    }

    private func clear() {
        subject = ""
        drive = false
        isAdmin = false
    }

    private func accept(_ data: Data) throws {
        let identity = try JSONDecoder().decode(Identity.self, from: data)
        subject = identity.subject ?? ""
        drive = identity.drive ?? false
        isAdmin = identity.role == "admin"
    }

    func perform(_ action: () async throws -> Void) async {
        guard !working else { return }
        working = true
        message = ""
        defer { working = false }
        do { try await action() }
        catch is CancellationError { return }
        catch { message = error.localizedDescription }
    }

    func refresh() async throws {
        let data = try await request("session")
        try accept(data)
    }

    func admin(_ username: String, _ password: String) async throws {
        let data = try await request("admin-session", method: "POST",
                                     body: ["username": username, "password": password])
        try accept(data)
    }

    func google() async throws {
        let login = try CloudLogin()
        defer { browser = nil }
        let response: URL = try await withCheckedThrowingContinuation { continuation in
            let auth = ASWebAuthenticationSession(url: login.start, callbackURLScheme: "mileswrite") { url, _ in
                if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: CancellationError()) }
            }
            auth.presentationContextProvider = self
            auth.prefersEphemeralWebBrowserSession = true
            browser = auth
            if !auth.start() { continuation.resume(throwing: CloudFailure.service("无法打开登录窗口")) }
        }
        let data = try await request("auth/google/ios", method: "POST", body: login.exchange(response))
        try accept(data)
    }

    func disconnect() async throws {
        _ = try await request("drive-token", method: "DELETE")
        drive = false
    }

    func logout() async throws {
        defer {
            let cookies = session.configuration.httpCookieStorage
            for cookie in cookies?.cookies(for: CloudLogin.endpoint) ?? [] where cookie.name == "write_session" {
                cookies?.deleteCookie(cookie)
            }
            clear()
        }
        _ = try await request("session", method: "DELETE")
    }
}

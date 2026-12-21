import AuthenticationServices
import SwiftUI
import UIKit

/// No Apple tokens, receipts or account identifiers are persisted by the app.
/// A fresh launch opens guest notebooks until the owner signs in again.
@MainActor
enum NativeApple {
    static var enabledInBuild: Bool {
        #if NATIVE_APPLE_SIGN_IN && !STORE_LOCAL_FIRST
        return true
        #else
        return false
        #endif
    }

    struct Account {
        let user: String    // opaque ASAuthorizationAppleIDCredential.user, never email
        let workspace, receipt: String
        var body: [String: String] { ["workspace": workspace, "receipt": receipt] }
        var subject: String { "apple:" + workspace } // ':' is excluded from Google identities
    }
    struct Challenge: Decodable { let state, nonce: String }
    struct Capability: Decodable { let available: Bool }
    struct Result: Decodable { let workspace, receipt: String }
    struct Status: Decodable { let valid: Bool }
    struct Deletion: Decodable { let deleted: Bool }
    struct Proof { let user, identityToken, code: String }
    enum Endpoint: String { case capability, challenge, complete, status, logout }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: CloudTransport(), delegateQueue: nil)
    }()

    static func call<T: Decodable>(_ endpoint: Endpoint, _ body: [String: String]? = nil) async throws -> T {
        guard enabledInBuild, let url = URL(string: "https://miles.bar/write/api/auth/apple/native/" + endpoint.rawValue) else {
            throw CloudFailure.invalid
        }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await CloudTransport.send(request, session: session, deadline: .seconds(18))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 4096 else {
            throw CloudFailure.service(String(localized: "Apple 登录暂不可用，请重试。", table: "Sync"))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func validOpaque(_ value: String) -> Bool {
        value.utf8.count == 43 && value.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
    }

    static func authorize(purpose: String, expected: Account?, anchor: UIWindow) async throws -> [String: String] {
        var payload = ["purpose": purpose]
        if let expected { payload["workspace"] = expected.workspace }
        let ch: Challenge = try await call(.challenge, payload)
        guard validOpaque(ch.state), validOpaque(ch.nonce), anchor.windowScene?.activationState == .foregroundActive else {
            throw CloudFailure.invalid
        }
        let flow = AppleAuthorization(anchor: anchor)
        let proof = try await flow.run(ch)
        try Task.checkCancellation()
        guard expected == nil || expected?.user == proof.user else { throw CloudFailure.identity }
        return ["purpose": purpose, "state": ch.state, "user": proof.user,
                "identityToken": proof.identityToken, "authorizationCode": proof.code]
    }
}

@MainActor
private final class AppleAuthorization: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private let anchor: UIWindow
    private var controller: ASAuthorizationController?
    private var continuation: CheckedContinuation<NativeApple.Proof, Error>?
    private var state = ""
    init(anchor: UIWindow) { self.anchor = anchor }

    func run(_ challenge: NativeApple.Challenge) async throws -> NativeApple.Proof {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let request = ASAuthorizationAppleIDProvider().createRequest()
                request.state = challenge.state
                request.nonce = challenge.nonce
                // Identity only. Do not request the student's name or email.
                self.state = challenge.state
                self.continuation = continuation
                let controller = ASAuthorizationController(authorizationRequests: [request])
                self.controller = controller
                controller.delegate = self
                controller.presentationContextProvider = self
                controller.performRequests()
            }
        } onCancel: {
            Task { @MainActor in
                self.controller?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
              apple.state == state, !apple.user.isEmpty,
              let token = apple.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = apple.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else {
            finish(.failure(CloudFailure.invalid)); return
        }
        finish(.success(.init(user: apple.user, identityToken: token, code: code)))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if (error as? ASAuthorizationError)?.code == .canceled { finish(.failure(CancellationError())) }
        else { finish(.failure(CloudFailure.service(String(localized: "Apple 登录暂不可用，请重试。", table: "Sync")))) }
    }

    private func finish(_ result: Swift.Result<NativeApple.Proof, Error>) {
        let pending = continuation
        continuation = nil
        controller = nil
        pending?.resume(with: result)
    }
}

/// System-drawn and system-localized button; presenter is precisely the scene tapped.
struct NativeAppleButton: UIViewRepresentable {
    let action: @MainActor (UIWindow) -> Void
    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: .signIn, style: .black)
        button.cornerRadius = 12
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ uiView: ASAuthorizationAppleIDButton, context: Context) { context.coordinator.action = action }
    func makeCoordinator() -> Coordinator { Coordinator(action: action) }
    @MainActor final class Coordinator: NSObject {
        var action: @MainActor (UIWindow) -> Void
        init(action: @escaping @MainActor (UIWindow) -> Void) { self.action = action }
        @objc func tapped(_ sender: UIControl) {
            if let window = sender.window { action(window) }
        }
    }
}

/// Resolve destructive reauthorization from the account sheet's actual scene, not a global window list.
struct AppleSceneProbe: UIViewRepresentable {
    final class Reference { weak var view: UIView? }
    let reference: Reference
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        reference.view = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { reference.view = uiView }
}

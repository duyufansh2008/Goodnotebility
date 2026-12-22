import Foundation

enum CloudFailure: LocalizedError {
    case service(String), invalid, exceeded, identity, conflict, transient, unmappable
    var errorDescription: String? {
        switch self {
        case .service(let message): return NSLocalizedString(message, comment: "")
        case .invalid: return String(localized: "无法验证服务器响应", table: "Sync")
        case .exceeded: return String(localized: "资料超过本机处理范围，请在网页中分批导出", table: "Sync")
        case .identity: return String(localized: "账号已变更，请重新打开", table: "Sync")
        case .conflict: return String(localized: "云端记录已变化，上传已暂停。请核对远端版本，本机编辑已保留。", table: "Sync")
        case .transient: return String(localized: "Google Drive 暂不可用，请稍后重试。", table: "Sync")
        case .unmappable: return String(localized: "此画板有无法安全对应的笔迹或文档。请另存本机副本，原云端画板不会被修改。", table: "Sync")
        }
    }
}

// Reject redirects on requests that can carry authenticated data.
final class CloudTransport: NSObject, URLSessionTaskDelegate {
    // URLSession's request timeout is an idle timeout. A response that
    // trickles in can keep resetting it. Bound each exchange independently
    // and cancel the actual request before reporting failure to the caller.
    static func send(_ request: URLRequest, session: URLSession, deadline: Duration) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask { try await session.data(for: request) }
            group.addTask {
                try await Task.sleep(for: deadline)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    // Keep credential selection and response handling on the account actor.
    // Building a request alone cannot read or change the current session.
    static func prepare(path: String, method: String, body: [String: String]?, payload: Data?,
                        native: Bool, subject: String, controlTimeout: Duration) throws
        -> (request: URLRequest, deadline: Duration?) {
        guard let url = URL(string: "https://miles.bar/write/api/" + path),
              url.host == "miles.bar", url.path.hasPrefix("/write/api/") else { throw CloudFailure.invalid }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if native {
            request.httpShouldHandleCookies = false
        } else if !subject.isEmpty { request.setValue(subject, forHTTPHeaderField: "X-Write-Subject") }
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        if let payload { request.httpBody = payload }
        if request.httpBody != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if ["session", "drive-token", "notability-token", "admin-session", "auth/google/ios", "account/delete"].contains(path) {
            let timeout = path == "session" ? min(controlTimeout, .seconds(8)) : controlTimeout
            request.timeoutInterval = path == "session" ? 8 : 20
            return (request, timeout)
        }
        // Journal requests may contain large documents.
        return (request, nil)
    }
}

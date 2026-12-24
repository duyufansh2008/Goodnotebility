import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

// Both URLProtocol fixtures are driven synchronously by URL loading on arbitrary threads.
// The reference is shareable, but the value is only accessible inside this one lock.
// The type constraints keep each stored value, capture and returned snapshot Sendable.
final class LockedDriveFixtureState<State: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: State

    init(_ value: State) { self.value = value }

    func withLock<Result: Sendable>(_ operation: @Sendable (inout State) -> Result) -> Result {
        lock.withLock { operation(&value) }
    }
}

// No OAuth request or Google API call leaves this test's ephemeral session.
// Every URL, including unexpected ones, is intercepted and fails closed.
final class DriveSessionStub: URLProtocol, @unchecked Sendable {
    private struct Configuration: Sendable {
        var payload: Data?
        var offline = false
        var hold: String?
        var tokenStatus = 200
        var partial = false
        var preferencesChanged = false
        var remotePreferences: Data?
        var listedChecksum: String?
        var recoveryBatches: [String: Data] = [:]
    }

    private struct State: Sendable {
        var config = Configuration()
        var attempts = 0, stopped = 0, waiting = 0, mediaCount = 0
        var uploadMethods: [String] = []
        var calls: [Call]?
    }

    enum Call: Sendable, Equatable {
        case grant, start, changes(String?), list, preferences, readPreferences, upload, other

        init(_ url: URL) {
            func field(_ name: String) -> String? {
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
            }
            switch url.path {
            case "/write/api/drive-token": self = .grant
            case "/drive/v3/changes/startPageToken": self = .start
            case "/drive/v3/changes": self = .changes(field("pageToken"))
            case "/drive/v3/files":
                self = field("q")?.contains("miles-write-ios-preferences-v1.json") == true ? .preferences : .list
            case "/drive/v3/files/settings": self = .readPreferences
            case "/upload/drive/v3/files": self = .upload
            default: self = .other
            }
        }
    }

    private static let fixture = LockedDriveFixtureState(State())

    // Opt in only in request-count tests. Never record headers or payloads.
    static func takeCalls() -> [Call] {
        fixture.withLock { state in
            let calls = state.calls ?? []
            state.calls = []
            return calls
        }
    }

    static func setFeed(offline: Bool = false, preferencesChanged: Bool = false) {
        fixture.withLock {
            $0.config.offline = offline
            $0.config.preferencesChanged = preferencesChanged
        }
    }

    static func setRemotePreferences(_ data: Data) {
        fixture.withLock { $0.config.remotePreferences = data }
    }

    static func update(_ data: Data?, offline: Bool, hold: String? = nil, tokenStatus: Int = 200, partial: Bool = false, checksum: String? = nil) {
        let config = Configuration(payload: data, offline: offline, hold: hold, tokenStatus: tokenStatus,
                                   partial: partial, listedChecksum: checksum)
        fixture.withLock { $0 = State(config: config) }
    }

    static func configureRecovery(_ batches: [Data]) {
        fixture.withLock {
            $0.config.recoveryBatches = Dictionary(uniqueKeysWithValues: batches.enumerated().map { ("recovery-\($0.offset)", $0.element) })
        }
    }

    static var mediaReads: Int { fixture.withLock { $0.mediaCount } }
    static var reads: Int { fixture.withLock { $0.attempts } }
    static var transfers: (held: Int, cancelled: Int, methods: [String]) {
        fixture.withLock { ($0.waiting, $0.stopped, $0.uploadMethods) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        guard let path = request.url?.path else { return }
        Self.fixture.withLock { if path == $0.config.hold { $0.stopped += 1 } }
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let range = request.value(forHTTPHeaderField: "Content-Range")
        let config = Self.fixture.withLock { state in
            state.calls?.append(Call(url))
            if url.path == "/drive/v3/files/mock" { state.mediaCount += 1 }
            if url.path == "/drive/v3/changes" { state.attempts += 1 }
            if url.path == "/upload/drive/v3/files" { state.uploadMethods.append(range ?? url.query ?? "") }
            if url.path == state.config.hold { state.waiting += 1 }
            return state.config
        }
        if url.path == config.hold { return } // A connection which never delivers its response.
        var responseCode = 200
        let fixture = "drive-unittest"
        var headers = ["Content-Type": "application/json"]
        let json: [String: Any]
        switch url.path {
        case "/write/api/admin-session":
            json = ["subject": fixture, "drive": true, "role": "user", "expires": 4_000_000_000_000]
        case "/write/api/session":
            json = [:]
        case "/write/api/drive-token":
            guard request.value(forHTTPHeaderField: "X-Write-Subject") == fixture else {
                client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
                return
            }
            responseCode = config.tokenStatus
            json = ["subject": fixture, "token": "mock", "expires": 4_000_000_000_000]
        case "/drive/v3/changes/startPageToken":
            json = ["startPageToken": "initial"]
        case "/drive/v3/changes":
            if config.offline {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            var list: [[String: Any]] = []
            if config.preferencesChanged {
                list.append(["file": ["id": "settings", "name": "miles-write-ios-preferences-v1.json"]])
            }
            if let data = config.payload {
                var file = ["name": "miles-write-v1-mock.json", "id": "mock", "size": String(data.count)]
                file["sha256Checksum"] = config.listedChecksum
                list.append(["file": file])
            }
            json = ["newStartPageToken": "incremental", "changes": list]
        case "/drive/v3/files":
            if let preferences = config.remotePreferences, Call(url) == .preferences {
                json = ["files": [["id": "settings", "size": String(preferences.count)]]]
            } else {
                json = ["files": config.recoveryBatches.map { id, bytes in
                    ["id": id, "name": "miles-write-v1-\(id).json", "size": String(bytes.count)]
                }]
            }
        case "/drive/v3/files/settings" where config.remotePreferences != nil:
            json = [:]
        case "/drive/v3/files/mock":
            json = [:]
        case _ where config.recoveryBatches[url.lastPathComponent] != nil:
            json = [:]
        case "/upload/drive/v3/files":
            if request.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes */") == true {
                responseCode = 308
                headers["Range"] = "bytes=0-1048575"
            } else if let range = request.value(forHTTPHeaderField: "Content-Range") {
                let parts = range.split(whereSeparator: { " -/".contains($0) })
                guard parts.count == 4, let end = Int(parts[2]), let size = Int(parts[3]) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                if end + 1 < size {
                    responseCode = 308
                    headers["Range"] = "bytes=0-\(config.partial ? end - 1 : end)"
                }
            } else if url.query?.contains("uploadType=multipart") == true {
                let type = request.value(forHTTPHeaderField: "Content-Type") ?? ""
                guard type.hasPrefix("multipart/related; boundary=") else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
            } else { headers["Location"] = "https://www.googleapis.com/upload/drive/v3/files?upload_id=fixture" }
            json = ["id": "test-id"]
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: responseCode, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let body: Data?
        if url.path == "/drive/v3/files/settings" { body = config.remotePreferences }
        else if url.path == "/drive/v3/files/mock" { body = config.payload }
        else { body = config.recoveryBatches[url.lastPathComponent] ?? (try? JSONSerialization.data(withJSONObject: json)) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

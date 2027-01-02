import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

final class CloudTests: XCTestCase {
    // Only a Bool crosses back to the main actor, not XCTestCase or XCTWaiter.Result.
    private static func didFulfill(_ signal: XCTestExpectation) async -> Bool {
        await XCTWaiter.fulfillment(of: [signal], timeout: 2) == .completed
    }

    @MainActor
    func testCancelledBrowserWaitClosesOnlyThatSessionAndIgnoresItsLateReply() async throws {
        let first = CloudBrowserAuthorization()
        let obsolete = URL(fileURLWithPath: "/obsolete")
        var stops = 0
        let waiting = XCTestExpectation(description: "browser started")
        let cancelled = XCTestExpectation(description: "caller resumed on cancellation")
        let worker = Task { @MainActor in
            defer { cancelled.fulfill() }
            do {
                _ = try await first.response { reply in
                    waiting.fulfill()
                    return { stops += 1; reply(obsolete) }
                }
                XCTFail("Cancelled authorization must not return a URL")
            } catch is CancellationError {} catch { XCTFail("Unexpected failure: \(error)") }
        }
        let waitingInTime = await Self.didFulfill(waiting)
        XCTAssertTrue(waitingInTime)
        worker.cancel()
        let cancelledInTime = await Self.didFulfill(cancelled)
        XCTAssertTrue(cancelledInTime)
        XCTAssertEqual(stops, 1)
        first.cancel()
        XCTAssertEqual(stops, 1)

        let next = CloudBrowserAuthorization()
        let current = URL(fileURLWithPath: "/current")
        let url = try await next.response { reply in
            reply(current)
            return { XCTFail("Completed sheet must not be cancelled") }
        }
        XCTAssertEqual(url, current)
        next.cancel()
    }

    @MainActor
    func testBrowserUnavailableAndRetiredAttemptNeverExchangeAURL() async {
        let failed = CloudBrowserAuthorization()
        do {
            _ = try await failed.response { reply in
                reply(URL(fileURLWithPath: "/late"))
                throw URLError(.cannotLoadFromNetwork)
            }
            XCTFail("Start failure must win over a late system callback")
        } catch { XCTAssertEqual((error as? URLError)?.code, .cannotLoadFromNetwork) }

        let retired = CloudBrowserAuthorization()
        retired.cancel()
        do {
            _ = try await retired.response { _ in XCTFail("Retired attempt presented a sheet"); return {} }
            XCTFail("Retired authorization returned a URL")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testCallbackIsBoundToLoginAndDoesNotExposeProof() throws {
        let login = try CloudLogin()
        XCTAssertFalse(login.start.absoluteString.contains(login.verifier))
        let code = String(repeating: "x", count: 43)
        let location = "mileswrite://oauth/complete?state=" + login.state + "&code=" + code
        let callback = try XCTUnwrap(URL(string: location))
        XCTAssertEqual(try login.exchange(callback)["verifier"], login.verifier)
        let unrelated = try CloudLogin()
        XCTAssertThrowsError(try unrelated.exchange(callback))
        for value in [location + "&code=" + code, location + "#bad",
                      location.replacingOccurrences(of: "oauth/", with: "other/"),
                      location.replacingOccurrences(of: "complete?", with: "other?")] {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertThrowsError(try login.exchange(url))
        }
    }
}

extension CloudTests {
    @MainActor
    func testAutomaticSyncConsentIsPerLoginAndNotebook() {
        let id = UUID()
        let approved = CloudAccount.consent(subject: "one", expires: 123, id: id)
        XCTAssertEqual(approved, CloudAccount.consent(subject: "one", expires: 123, id: id))
        XCTAssertNotEqual(approved, CloudAccount.consent(subject: "two", expires: 123, id: id))
        XCTAssertNotEqual(approved, CloudAccount.consent(subject: "one", expires: 124, id: id))
        XCTAssertNotEqual(approved, CloudAccount.consent(subject: "one", expires: 123, id: UUID()))
    }
}

extension CloudTests {
    func textBoard(_ rows: [String: String]) throws -> Data {
        let strokes: [[String: Any]] = rows.map { key, value in
            ["id": key, "tool": "text", "text": value, "x": 40, "y": 60,
             "width": 230, "size": 20, "color": "#000000"]
        }
        let file: [String: Any] = ["format": "miles-write", "version": 4, "strokes": strokes]
        return try JSONSerialization.data(withJSONObject: file)
    }

    func texts(_ copy: CloudCopy) throws -> [String: String] {
        var result: [String: String] = [:]
        try CloudArchive.enumerate(copy.data) { items in
            for item in items {
                let id = try XCTUnwrap(item["id"] as? String)
                result[id] = item["text"] as? String
            }
        }
        return result
    }

    func testSettingsAllowlistExcludesConsentAndPrivateSwitches() throws {
        let id = "DrivePreferences.fixture." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set("dark", forKey: "writeAppearance")
        defaults.set(true, forKey: "shapeAssist")
        let localOnly = ["Drive.consent.fake", "localOCR", "imageOCR", "autoName", "holdToSendScreenshot",
                         "tutorSearchWorkspace", "showPerformanceDiagnostics"]
        for key in localOnly { defaults.set(true, forKey: key) }
        defaults.set(true, forKey: "meter")
        defaults.set(false, forKey: "summonAssistant")
        defaults.set(Data("local sample".utf8), forKey: "performanceCheckpoint.v1")
        defaults.set(PencilPressure.soft.rawValue, forKey: "pencilPressure")
        let snapshot = DrivePreferences(defaults: defaults)
        let bytes = try JSONEncoder().encode(snapshot)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(doc.keys), ["appearance", "version", "hover", "shapes", "lowPower", "prediction", "fingerDrawing", "writing"])
        let writing = try XCTUnwrap(doc["writing"] as? [String: Any])
        XCTAssertEqual(Set(writing.keys), ["pencilTap", "pencilSqueeze", "pressure", "focusPrompt", "summonAssistant",
                                           "metalInk", "performanceMeter", "readerFontSize", "journalLanguage"])
        XCTAssertEqual(writing["performanceMeter"] as? Bool, true)
        XCTAssertEqual(writing["summonAssistant"] as? Bool, false)
        for key in localOnly { defaults.set(false, forKey: key) }
        defaults.set(false, forKey: "meter")
        defaults.set(true, forKey: "summonAssistant")
        defaults.set(Data("different sample".utf8), forKey: "performanceCheckpoint.v1")
        defaults.set("system", forKey: "writeAppearance")
        defaults.set(PencilPressure.standard.rawValue, forKey: "pencilPressure")
        try snapshot.install(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "pencilPressure"), PencilPressure.soft.rawValue)
        XCTAssertEqual(defaults.string(forKey: "writeAppearance"), "dark")
        for key in localOnly { XCTAssertFalse(defaults.bool(forKey: key), key) }
        XCTAssertTrue(defaults.bool(forKey: "meter"))
        XCTAssertFalse(defaults.bool(forKey: "summonAssistant"))
        XCTAssertEqual(defaults.data(forKey: "performanceCheckpoint.v1"), Data("different sample".utf8))
        var malformed = snapshot
        malformed.appearance = "unsupported"
        XCTAssertThrowsError(try malformed.install(defaults: defaults))
    }
}

extension CloudTests {
    func testGoogleCallbackRegisteredBesideNativeScheme() throws {
        let client = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String)
        #if LOCAL_IPAD_XCTEST
        // The side-by-side test host must never intercept links intended for the installed app.
        // Check the original declaration separately from isolation of the installed test host.
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes"))
        let url = try XCTUnwrap(Bundle(for: CloudTests.self).url(forResource: "SourceRegistration", withExtension: "plist"))
        let source = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(source["GIDClientID"] as? String, client)
        let callbacks = try XCTUnwrap(source["CFBundleURLTypes"] as? [[String: Any]])
        #else
        let callbacks = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        #endif
        let schemes = callbacks.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(schemes.contains(client.components(separatedBy: ".").reversed().joined(separator: ".")))
        XCTAssertTrue(schemes.contains("mileswrite"))
        XCTAssertNotEqual(NativeGoogle.appData, NativeGoogle.readOnly)
        let login = NativeGoogle(workspace: "local", session: 42)
        XCTAssertFalse(login.drive)
        XCTAssertFalse(login.notes)
    }
}

extension CloudTests {
    @MainActor
    func testTutorPermissionUsesWorkspaceReceiverAndActualScope() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let permissions = TutorPermissions(defaults: defaults)
        var prompts: [TutorDisclosure] = []
        var transmissions = 0
        func send(_ scope: String, _ receiver: String, _ categories: TutorDisclosure, allow: Bool = true) async throws {
            try await permissions.authorize(categories, scope: scope, receiver: receiver, label: receiver,
                                             validate: {}, prompt: { _, delta in prompts.append(delta); return allow })
            transmissions += 1
        }
        let endpoint = "https://fixture.example/v1"
        do { try await send("guest", endpoint, .question, allow: false); XCTFail("Denied payload was sent") }
        catch { XCTAssertEqual(transmissions, 0) }
        try await send("guest", endpoint, .question)
        try await send("guest", endpoint, .question)
        XCTAssertEqual(prompts, [.question, .question])
        try await send("guest", endpoint, [.question, .materials])
        XCTAssertEqual(prompts.last, .materials)
        XCTAssertFalse(permissions.permits(.question, scope: "other", receiver: endpoint))
        XCTAssertFalse(permissions.permits(.question, scope: "guest", receiver: "https://another.example"))
        permissions.revoke("guest")
        XCTAssertFalse(permissions.permits(.question, scope: "guest", receiver: endpoint))
        try await send("guest", endpoint, .question)
        XCTAssertEqual(prompts.count, 4)
        XCTAssertEqual(transmissions, 4)
    }

    @MainActor
    func testTutorDisclosureSeparatesNamingMaterialsAndRecording() {
        XCTAssertEqual(TutorDisclosure.content(["question":"abc"], naming: false), .question)
        XCTAssertEqual(TutorDisclosure.content(["context":"abc","pages":["sample"]], naming: true), [.naming, .materials])
        XCTAssertEqual(TutorDisclosure.content(["recordingSummary":true,"study":"fixture"], naming: false), .transcript)
        XCTAssertEqual(TutorDisclosure.content(["board":["items":[["kind":"pdf"]]]], naming: false), [.question, .materials])
        XCTAssertEqual(TutorDisclosure.content(["board":["items":[["kind":"recording"]]]], naming: false),
                       [.question, .materials, .transcript])
    }
}

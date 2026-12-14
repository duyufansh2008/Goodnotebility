import MetricKit
import SwiftUI

/// Only fixed activity names survive a restart. Never log a board ID, a
/// coordinate, a document name, a URL, an error description or any user input.
@MainActor
enum DeviceEvents {
    enum Event: String { case launch, writing, zoom, object, memoryWarning, saveFailed }
    static let key = "deviceEvents.v1"
    private(set) static var recent = (UserDefaults.standard.stringArray(forKey: key) ?? [])
        .compactMap(Event.init(rawValue:))

    static func record(_ event: Event) {
        guard event == .launch || recent.last != event else { return }
        recent = Array(recent.suffix(31)) + [event]
        UserDefaults.standard.set(recent.map(\.rawValue), forKey: key)
    }
}

struct DeviceReport: Encodable {
    struct Crash: Codable {
        let signal, exception: Int
        let binary: UUID?
        let offsets: [Int]
    }
    let schema = 1
    let version, system, device: String
    let build, memoryMB, thermal, refreshHz, zoom: Int
    let lowPower, metal: Bool
    let events: [String]
    let frameMicros: [Int]
    let crashes: [Crash]

    @MainActor init(board: CanvasController) {
        version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        let os = ProcessInfo.processInfo.operatingSystemVersion
        system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        memoryMB = Int(PerformanceDiagnostics.memoryMB() ?? 0)
        thermal = ProcessInfo.processInfo.thermalState.rawValue
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        metal = board.liveInk.metalAttached
        zoom = board.zoomPercent
        refreshHz = board.meter.screen?.maximumFramesPerSecond ?? board.meter.displayHz
        events = DeviceEvents.recent.map(\.rawValue)
        frameMicros = board.meter.recentIntervals.compactMap {
            guard $0.isFinite, $0 >= 0 else { return nil }
            return Int(min($0, 10) * 1_000_000)
        }
        crashes = CrashSummaries.saved
    }

    func send() async throws -> String {
        var request = URLRequest(url: URL(string: "https://miles.bar/write/api/ios/diagnostics")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("https://miles.bar", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(self)
        let session = URLSession(configuration: .ephemeral, delegate: NoReportRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        struct Receipt: Decodable { let id: UUID }
        guard (response as? HTTPURLResponse)?.statusCode == 201 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Receipt.self, from: data).id.uuidString.lowercased()
    }
}

private final class NoReportRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MetricKit may deliver reports after a later launch. Keep only the numeric
// exception and app-relative frame offsets, never the system's raw payload.
final class CrashSummaries: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashSummaries()
    private static let key = "deviceCrashes.v1"
    static var saved: [DeviceReport.Crash] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let values = try? JSONDecoder().decode([DeviceReport.Crash].self, from: data) else { return [] }
        return Array(values.suffix(3))
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let crashes = payloads.flatMap { $0.crashDiagnostics ?? [] }.suffix(3)
        guard !crashes.isEmpty else { return }
        var next = Self.saved
        for crash in crashes {
            let data = crash.callStackTree.jsonRepresentation()
            let frames = Self.appFrames(data)
            next.append(.init(signal: crash.signal?.intValue ?? -1, exception: crash.exceptionType?.intValue ?? -1,
                              binary: frames.0, offsets: frames.1))
        }
        if let data = try? JSONEncoder().encode(Array(next.suffix(3))) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static func appFrames(_ data: Data) -> (UUID?, [Int]) {
        typealias Object = [String: Any]
        guard data.count <= 8_000_000,
              let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let stacks = ((root["callStackTree"] as? Object) ?? root)["callStacks"] as? [Object],
              let stack = stacks.first(where: { $0["threadAttributed"] as? Bool == true }) ?? stacks.first,
              var frames = stack["callStackRootFrames"] as? [Object] else { return (nil, []) }
        var uuid: UUID?
        var offsets = [Int]()
        while let frame = frames.popLast(), offsets.count < 24 {
            if frame["binaryName"] as? String == "MilesWrite", let offset = frame["offsetIntoBinaryTextSegment"] as? Int,
               (0...Int(UInt32.max)).contains(offset) {
                uuid = uuid ?? UUID(uuidString: frame["binaryUUID"] as? String ?? "")
                offsets.append(offset)
            }
            if let children = frame["subFrames"] as? [Object] { frames.append(contentsOf: children) }
        }
        return (uuid, offsets)
    }
}

struct DeviceReportButton: View {
    let board: CanvasController
    @State private var confirm = false
    @State private var sending = false
    @State private var receipt: String?
    @State private var failed = false

    var body: some View {
        Button {
            confirm = true
        } label: {
            HStack {
                Label(settingText("发送设备日志"), systemImage: "paperplane")
                if sending { ProgressView() }
            }.frame(minHeight: 44)
        }
        .disabled(sending)
        .accessibilityIdentifier("send-device-log")
        .alert(settingText("发送设备日志到 miles.bar？"), isPresented: $confirm) {
            Button(settingText("取消"), role: .cancel) {}
            Button(settingText("发送")) {
                sending = true
                failed = false
                receipt = nil
                Task {
                    defer { sending = false }
                    do { receipt = try await DeviceReport(board: board).send() }
                    catch { failed = true }
                }
            }
        } message: {
            Text(settingText("仅发送本次诊断包，包含设备类型、系统与应用版本、内存与性能数据、最近操作类型及可用的崩溃摘要。服务器保留 14 天。不含笔记、截图、录音或账号信息。"))
        }
        if let receipt {
            Text(settingText("已发送，报告编号")).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim: receipt).font(.footnote.monospaced()).textSelection(.enabled)
        }
        if failed {
            Text(settingText("未收到回执，请检查网络后重试。")).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

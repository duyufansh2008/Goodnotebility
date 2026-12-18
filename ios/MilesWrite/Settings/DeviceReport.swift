import MetricKit
import SwiftUI

/// Only fixed activity names survive a restart. Never log a board ID, a
/// coordinate, a document name, a URL, an error description or any user input.
@MainActor
enum DeviceEvents {
    enum Event: String { case launch, writing, zoom, object, memoryWarning, saveFailed }
    static let key = "deviceEvents.v1"
    private static let queue = DispatchQueue(label: "bar.miles.events", qos: .utility)
    private(set) static var recent = (UserDefaults.standard.stringArray(forKey: key) ?? [])
        .compactMap(Event.init(rawValue:))

    static func record(_ event: Event) {
        guard event == .launch || recent.last != event else { return }
        recent = Array(recent.suffix(31)) + [event]
        let snapshot = recent
        let storageKey = key
        queue.async { UserDefaults.standard.set(snapshot.map(\.rawValue), forKey: storageKey) }
    }
}

extension DeviceReport {
    @MainActor init(board: CanvasController) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let saved = CrashSummaries.saved
        self.init(samples: board.meter.sampleReport, incidents: saved.incidents, exits: saved.exits,
                  version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0",
                  system: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                  device: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone",
                  build: PerformanceArchive.build, memoryMB: Int(PerformanceDiagnostics.memoryMB() ?? 0),
                  thermal: ProcessInfo.processInfo.thermalState.rawValue,
                  refreshHz: board.meter.screen?.maximumFramesPerSecond ?? board.meter.displayHz,
                  zoom: board.zoomPercent, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled || board.lowPower,
                  metal: false, events: DeviceEvents.recent.map(\.rawValue),
                  frameMicros: board.meter.recentIntervals.map { Int(min($0, 10) * 1_000_000) },
                  crashes: saved.crashes)
    }

    func send() async throws -> (String, Bool) {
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
        let status = (response as? HTTPURLResponse)?.statusCode
        if schema == 2, status == 422 || status == 413 { return try await legacy.send() }
        guard status == 201 else { throw URLError(.badServerResponse) }
        return (try JSONDecoder().decode(Receipt.self, from: data).id.uuidString.lowercased(), schema == 2)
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
// The subscriber only owns an immutable queue; history writes are serialized on it.
final class CrashSummaries: NSObject, MXMetricManagerSubscriber, Sendable {
    static let shared = CrashSummaries()
    private static let key = "deviceCrashes.v2"
    private let queue = DispatchQueue(label: "bar.miles.system-diagnostics", qos: .utility)
    // MetricKit explicitly allows processing a delivered payload on a separate
    // thread. Only these read-only payloads can cross this bridge; they are
    // consumed on the serial queue and never retained as part of history.
    private struct Delivery: @unchecked Sendable {
        let diagnostics: [MXDiagnosticPayload]
        let metrics: [MXMetricPayload]
    }

    static var saved: DiagnosticHistory {
        if let data = UserDefaults.standard.data(forKey: key),
           let values = try? JSONDecoder().decode(DiagnosticHistory.self, from: data) { return values }
        let data = UserDefaults.standard.data(forKey: "deviceCrashes.v1") ?? Data()
        let old = (try? JSONDecoder().decode([DeviceReport.Crash].self, from: data)) ?? []
        return DiagnosticHistory(crashes: Array(old.suffix(3)))
    }

    // Fetch missed deliveries off the main thread. Sampling never installs a
    // signal handler and is not required for diagnostics delivered by iPadOS.
    func start() {
        MXMetricManager.shared.add(self)
        queue.async {
            let manager = MXMetricManager.shared
            self.receive(manager.pastDiagnosticPayloads, metrics: manager.pastPayloads)
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        enqueue(Delivery(diagnostics: payloads, metrics: []))
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        enqueue(Delivery(diagnostics: [], metrics: payloads))
    }

    private func enqueue(_ delivery: Delivery) {
        queue.async { self.receive(delivery.diagnostics, metrics: delivery.metrics) }
    }

    private static func numericVersion(_ raw: String) -> String? {
        guard raw.utf8.count <= 24, raw.range(of: #"^[0-9]{1,10}(?:\.[0-9]{1,5}){0,2}$"#, options: .regularExpression) != nil
        else { return nil }
        return raw
    }

    private func receive(_ diagnostics: [MXDiagnosticPayload], metrics: [MXMetricPayload]) {
        guard !diagnostics.isEmpty || !metrics.isEmpty else { return }
        var next = Self.saved
        for payload in diagnostics {
            let period = Int(payload.timeStampEnd.timeIntervalSince1970)
            for (index, crash) in (payload.crashDiagnostics ?? []).enumerated().suffix(16) {
                if next.crashes.contains(where: { $0.period == period && $0.occurrence == index }) { continue }
                let frames = autoreleasepool { DiagnosticHistory.appFrames(crash.callStackTree.jsonRepresentation()) }
                next.add(.init(signal: min(255, max(-1, crash.signal?.intValue ?? -1)),
                               exception: min(65535, max(-1, crash.exceptionType?.intValue ?? -1)),
                               binary: frames.0, offsets: frames.1, version: Self.numericVersion(crash.applicationVersion),
                               period: period, occurrence: index))
            }
            let hangs = payload.hangDiagnostics ?? []
            let longest = hangs.map { $0.hangDuration.converted(to: .milliseconds).value }.filter(\.isFinite).max() ?? 0
            let cpu = payload.cpuExceptionDiagnostics?.count ?? 0
            let disk = payload.diskWriteExceptionDiagnostics?.count ?? 0
            if !hangs.isEmpty || cpu > 0 || disk > 0 {
                next.incidents.removeAll { $0.period == period }
                next.incidents.append(.init(period: period, hangs: hangs.count,
                                           longestHangMS: Int(min(86_400_000, max(0, longest))),
                                           cpu: cpu, disk: disk))
            }
        }
        next.incidents = Array(next.incidents.sorted { $0.period < $1.period }.suffix(8))
        for payload in metrics {
            let period = Int(payload.timeStampEnd.timeIntervalSince1970)
            // Local aggregates only. Keep the upload schema and consent unchanged.
            if period > UserDefaults.standard.integer(forKey: "lastMetricPeriod"),
               let cpu = payload.cpuMetrics, let disk = payload.diskIOMetrics {
                let totals = [cpu.cumulativeCPUTime.converted(to: .seconds).value,
                              disk.cumulativeLogicalWrites.converted(to: .megabytes).value]
                UserDefaults.standard.set(totals, forKey: "lastMetricTotals")
                UserDefaults.standard.set(period, forKey: "lastMetricPeriod")
            }
            guard let exits = payload.applicationExitMetrics, period > (next.exits?.period ?? 0) else { continue }
            let fg = exits.foregroundExitData, bg = exits.backgroundExitData
            next.exits = .init(period: period, version: Self.numericVersion(payload.latestApplicationVersion),
                               mixedVersions: payload.includesMultipleApplicationVersions,
                               abnormal: fg.cumulativeAbnormalExitCount, badAccess: fg.cumulativeBadAccessExitCount,
                               watchdog: fg.cumulativeAppWatchdogExitCount, memoryLimit: fg.cumulativeMemoryResourceLimitExitCount,
                               backgroundWatchdog: bg.cumulativeAppWatchdogExitCount,
                               backgroundMemoryLimit: bg.cumulativeMemoryResourceLimitExitCount,
                               backgroundPressure: bg.cumulativeMemoryPressureExitCount)
        }
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.key)
            UserDefaults.standard.removeObject(forKey: "deviceCrashes.v1")
        }
    }

}

struct DeviceReportButton: View {
    let board: CanvasController
    @State private var confirm = false
    @State private var sending = false
    @State private var receipt: String?
    @State private var failed = false
    @State private var exportFailed = false
    @State private var crashCount = 0
    @State private var partial = false
    @State private var export: TutorShare?

    var body: some View {
        LabeledContent(settingText("本机崩溃摘要"), value: String(crashCount))
            .task { crashCount = CrashSummaries.saved.crashes.count }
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
                    do {
                        let result = try await DeviceReport(board: board).send()
                        receipt = result.0
                        partial = !result.1
                    }
                    catch { failed = true }
                }
            }
        } message: {
            Text(settingText("将发送设备和版本信息、内存、近期操作类型、采样统计及系统提供的崩溃、卡顿与退出摘要。服务器保留 14 天。不含笔记、截图、录音或账号信息。"))
        }
        Button {
            exportFailed = false
            do {
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Goodnotebility-\(UUID().uuidString).json")
                try JSONEncoder().encode(DeviceReport(board: board)).write(to: file, options: [.atomic, .completeFileProtection])
                export = TutorShare(url: file)
            } catch { exportFailed = true }
        } label: {
            Label(settingText("导出本机诊断报告"), systemImage: "square.and.arrow.up")
        }
        .sheet(item: $export) { TutorShareSheet(url: $0.url) }
        if exportFailed {
            Text(settingText("无法导出诊断报告，请检查可用存储空间。")).font(.footnote).foregroundStyle(.secondary)
        }
        if let receipt {
            if partial {
                Text(settingText("服务器仅接收了兼容摘要，完整报告可在本机导出。")).font(.footnote).foregroundStyle(.secondary)
            }
            Text(settingText("已发送，报告编号")).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim: receipt).font(.footnote.monospaced()).textSelection(.enabled)
        }
        if failed {
            Text(settingText("未收到回执，请检查网络后重试。")).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

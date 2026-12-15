import Foundation

/// Lifetime totals stay independent of the bounded window used for charts.
struct TimingTotals: Codable, Equatable, Sendable {
    private(set) var count = 0
    private(set) var totalMicros: Int64 = 0
    private(set) var peakMicros = 0
    private(set) var over50ms = 0

    mutating func record(_ seconds: TimeInterval) {
        let us = max(1, Int((min(seconds, 3_600) * 1_000_000).rounded()))
        count += 1
        totalMicros += Int64(us)
        peakMicros = max(peakMicros, us)
        if us >= 50_000 { over50ms += 1 }
    }
}

/// Reserve memory only on opt-in. The callback writes one slot. No sorting,
/// copies, locking, timers or publication of individual samples on this path.
struct TimingSeries {
    static let capacity = 1200
    private(set) var values = [TimeInterval]()
    private(set) var next = 0
    private(set) var totals = TimingTotals()

    mutating func prepare() { values.reserveCapacity(Self.capacity) }
    mutating func add(_ seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0 else { return }
        totals.record(seconds)
        if values.count < Self.capacity { values.append(seconds) }
        else { values[next] = seconds }
        next = (next + 1) % Self.capacity
    }

    static func tail(_ values: [TimeInterval], next: Int, limit: Int = 60) -> [TimeInterval] {
        let n = min(limit, values.count)
        guard n > 0 else { return [] }
        let end = next % values.count
        return (0..<n).map { values[(end + values.count - n + $0) % values.count] }
    }
}

struct PerformanceCheckpoint: Codable, Equatable, Sendable {
    let build, updatedFrames, metal: Int
    let frames, callbacks, inputs: TimingTotals
}

struct TimingSummary: Codable, Sendable {
    let count, p95, p99: Int
    init(_ times: [TimeInterval]) {
        let sample = SettingsSample(times)
        count = sample.frames
        p95 = Int((min(3600, sample.p95) * 1e6).rounded())
        p99 = Int((min(3600, sample.p99) * 1e6).rounded())
    }
}

struct SampleReport: Codable, Sendable {
    let current: PerformanceCheckpoint
    let previous: PerformanceCheckpoint?
    let frames, callbacks, inputs, writing, pan, zoom, hover: TimingSummary
    let preferredHz: Int
}

/// The prior process's checkpoint can be useful after an unexpected exit.
/// Never infer a crash from a missing background notification.
enum PerformanceArchive {
    private static let key = "performanceCheckpoint.v1"
    private static let queue = DispatchQueue(label: "bar.miles.sampling", qos: .utility)
    static let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    @MainActor private(set) static var previous: PerformanceCheckpoint? = {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PerformanceCheckpoint.self, from: data)
    }()

    @MainActor static func save(_ value: PerformanceCheckpoint) {
        _ = previous
        queue.async {
            if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
        }
    }

    @MainActor static func clear() {
        previous = nil
        queue.async { UserDefaults.standard.removeObject(forKey: key) }
    }
}

struct DeviceReport: Encodable, Sendable {
    struct Crash: Codable, Equatable, Sendable {
        let signal, exception: Int
        let binary: UUID?
        let offsets: [Int]
        var version: String?
        var period: Int?
        var occurrence: Int?
    }
    struct Incident: Codable, Sendable {
        let period, hangs, longestHangMS, cpu, disk: Int
    }
    struct Exits: Codable, Sendable {
        let period: Int
        let version: String?
        let mixedVersions: Bool
        let abnormal, badAccess, watchdog, memoryLimit: Int
        let backgroundWatchdog, backgroundMemoryLimit, backgroundPressure: Int
    }
    var schema = 2
    var samples: SampleReport?
    var incidents: [Incident]?
    var exits: Exits?
    let version, system, device: String
    let build, memoryMB, thermal, refreshHz, zoom: Int
    let lowPower, metal: Bool
    let events: [String]
    let frameMicros: [Int]
    var crashes: [Crash]

    // A legacy server accepts only v1. Do not retry ambiguous failures or
    // claim a full transfer if only the compatibility summary was accepted.
    var legacy: DeviceReport {
        var copy = self
        copy.schema = 1
        copy.samples = nil
        copy.exits = nil
        copy.incidents = nil
        copy.crashes = crashes.suffix(3).map {
            Crash(signal: $0.signal, exception: $0.exception, binary: $0.binary, offsets: $0.offsets)
        }
        return copy
    }
}

struct DiagnosticHistory: Codable {
    var crashes: [DeviceReport.Crash] = []
    var incidents: [DeviceReport.Incident] = []
    var exits: DeviceReport.Exits?

    mutating func add(_ crash: DeviceReport.Crash) {
        // MetricKit can replay a payload on the next launch. An ordinal
        // retains distinct occurrences with an identical stack in one batch.
        if crashes.contains(where: { $0.period == crash.period && $0.occurrence == crash.occurrence }) { return }
        crashes.removeAll { $0.period == nil && $0.signal == crash.signal && $0.exception == crash.exception &&
            $0.binary == crash.binary && $0.offsets == crash.offsets }
        crashes.append(crash)
        crashes = Array(crashes.sorted { ($0.period ?? 0) < ($1.period ?? 0) }.suffix(16))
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

struct SettingsSample {
    let frames: Int
    let fps: Int
    let p95, p99: TimeInterval
    init(_ intervals: [TimeInterval]) {
        let valid = intervals.filter { $0.isFinite && $0 > 0 }.sorted()
        frames = valid.count
        fps = valid.isEmpty ? 0 : Int((Double(valid.count) / valid.reduce(0, +)).rounded())
        p99 = valid.isEmpty ? 0 : valid[Int(ceil(Double(valid.count) * 0.99)) - 1]
        p95 = valid.isEmpty ? 0 : valid[Int(ceil(Double(valid.count) * 0.95)) - 1]
    }
}

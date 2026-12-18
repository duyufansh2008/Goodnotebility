import CryptoKit
import Foundation
import os
import SwiftUI

func searchText(_ key: String, _ number: Int? = nil) -> String {
    let text = NSLocalizedString(key, tableName: "Search", comment: "")
    guard let number else { return text }
    return String(format: text, Int32(clamping: number))
}

enum SearchModel: String, CaseIterable {
    case small, medium, quality, vision
    static let initial = SearchModel.small

    // Text-only passes do not create a download task or start an ONNX session.
    static func passes(enabled: Bool, paused: Bool) -> [Bool] {
        enabled && !paused ? [false, true] : [false]
    }

    var title: String {
        switch self {
        case .vision: return "Apple Vision"
        case .small: return "PP-OCRv6 Small · 26 MB"
        case .medium: return "PP-OCRv6 Medium · 82 MB"
        case .quality: return "PP-OCRv6 " + searchText("增强") + " · 160 MB"
        }
    }

    static func checkPower() throws {
        try Task.checkCancellation()
        let process = ProcessInfo.processInfo
        guard !UserDefaults.standard.bool(forKey: "lowPower"), !process.isLowPowerModeEnabled, ![.serious, .critical].contains(process.thermalState) else {
            throw CancellationError()
        }
    }
}

/// Only count files missing from the verified cache. Never treat cached bytes as network traffic.
struct SearchTransfer: Sendable {
    enum Phase: String, Sendable {
        case checking = "正在检查本机模型"
        case managedDownload = "正在从 Apple 下载识别文件"
        case downloading = "正在下载识别文件"
        case verifying = "正在校验识别文件"
        case loading = "正在加载本机模型"
    }
    let phase: Phase
    var received = 0
    var total = 0
    var bytesPerSecond: Double = 0
    var sampledAt = ProcessInfo.processInfo.systemUptime

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

    func speed(at time: TimeInterval) -> Double {
        phase == .downloading && time - sampledAt < 2 ? bytesPerSecond : 0
    }

    static func size(_ count: Double) -> String {
        if count >= 1_000_000 { return String(format: "%.2f MB", count / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1f KB", count / 1_000) }
        return "\(Int(count)) B"
    }
}

/// Per-file samples use URLSession's cumulative count and monotonic time, including on slow links.
struct SearchTransferMeter: Sendable {
    var time = ProcessInfo.processInfo.systemUptime
    private(set) var bytes = 0

    mutating func sample(_ count: Int, at now: TimeInterval) -> Double? {
        let interval = now - time
        guard interval >= 0.25, count > bytes else { return nil }
        let rate = Double(count - bytes) / interval
        bytes = count
        time = now
        return rate
    }
}

struct SearchTransferView: View {
    let transfer: SearchTransfer

    var body: some View {
        if transfer.total > 0 {
            VStack(alignment: .leading, spacing: 7) {
                ProgressView(value: transfer.fraction) {
                    Text(searchText(transfer.phase.rawValue) + " · \(Int(transfer.fraction * 100))%")
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let amount = SearchTransfer.size(Double(transfer.received)) + " / " + SearchTransfer.size(Double(transfer.total))
                    let rate = SearchTransfer.size(transfer.speed(at: ProcessInfo.processInfo.systemUptime))
                    Text(transfer.phase == .downloading ? amount + " · " + rate + "/s" : amount)
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            ProgressView(searchText(transfer.phase.rawValue))
        }
    }
}

enum SearchModelError: LocalizedError {
    case integrity, invalid, unavailable, changed
    case chooseSource(appleAvailable: Bool)
    var errorDescription: String? {
        switch self {
        case .chooseSource: return searchText("此识别模型尚未安装。请选择下载来源，笔记仍可离线使用。")
        case .changed: return searchText("画板或识别模型已更新，请重试。")
        case .integrity: return searchText("识别文件校验失败。请重新下载。")
        case .invalid: return searchText("模型输出与字典不匹配，请重新加载。")
        case .unavailable: return searchText("无法下载图片识别模型。请重试，手写识别仍可使用。")
        }
    }
}

/// Pin the deployment's search-v1 digest as well as the file length. Do not trust a remote
/// manifest to authorize a different ONNX graph. Only the immutable, public model URL is fetched.
struct SearchAsset: Sendable {
    let name: String, bytes: Int, digest: String

    static let directory = URL.cachesDirectory.appending(path: "MilesWrite-search-v1", directoryHint: .isDirectory)

    var url: URL { Self.directory.appending(path: name) }

    // Immutable upstream locations for PaddlePaddle and Goodnotebility. No board, account,
    // search term or correction ever enters a download request.
    struct Origin: Sendable {
        let url: URL
        let bytes: Int
        let yamlHash: String?
    }

    var upstream: Origin? {
        let repo: String, revision: String
        switch name {
        case "det.onnx":
            repo = "PP-OCRv5_mobile_det_onnx"
            revision = "e6f4fa85f00e168c862bc462aebca69eef9b3d3d"
        case "medium-det.onnx":
            repo = "PP-OCRv6_medium_det_onnx"
            revision = "61323801669c338b7891481ec7bac61ce31b576a"
        case "small.onnx", "small.json":
            repo = "PP-OCRv6_small_rec_onnx"
            revision = "b8f84f0b80c529de40b4fbb3544b84fa7233a513"
        case "medium.onnx", "medium.json":
            repo = "PP-OCRv6_medium_rec_onnx"
            revision = "50c7eacafc52fa7bcf4194e8cd08e46f8558504b"
        default: return nil
        }
        let base = "https://huggingface.co/PaddlePaddle/\(repo)/resolve/\(revision)/inference."
        if name.hasSuffix(".json") {
            let small = name == "small.json"
            return Origin(url: URL(string: base + "yml")!, bytes: small ? 150579 : 150580,
                          yamlHash: small ? "ab078671bb49f06228eadccd34f1bb501e157f7a047095ffb943ba81512c77d1"
                                          : "991b700facf5b50a7de193468207d5f4255b538dde0d312ae3b7c7a9b6873129")
        }
        return Origin(url: URL(string: base + "onnx")!, bytes: bytes, yamlHash: nil)
    }

    static func permitsRedirect(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.port == nil || url.port == 443,
              url.user == nil, url.password == nil else { return false }
        return host == "huggingface.co" || host.hasSuffix(".cdn.hf.co") || host == "cas-bridge.xethub.hf.co"
    }

    // Decode just this fixed, pre-hashed one-scalar-per-row dictionary. Avoid a
    // general YAML interpreter, then verify the canonical JSON against our old pin.
    static func canonicalDictionary(_ data: Data, hash: String) throws -> Data {
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash,
              let text = String(data: data, encoding: .utf8),
              let marker = text.range(of: "  character_dict:\n") else { throw SearchModelError.integrity }
        var labels = [""]
        for row in text[marker.upperBound...].split(separator: "\n") {
            let bytes = row.utf8
            guard bytes.starts(with: [32, 32, 45, 32]) else { throw SearchModelError.invalid }
            let value = bytes.dropFirst(4)
            let label: String
            if value.first == 39 && value.last == 39 {
                label = String(decoding: value.dropFirst().dropLast(), as: UTF8.self)
                    .replacingOccurrences(of: "''", with: "'")
            } else { label = String(decoding: value, as: UTF8.self) }
            guard label.unicodeScalars.count == 1 else { throw SearchModelError.invalid }
            labels.append(label)
        }
        labels.append(" ")
        guard labels.count == 18710 else { throw SearchModelError.invalid }
        return try JSONSerialization.data(withJSONObject: labels, options: [.withoutEscapingSlashes])
    }

    static func suite(_ model: SearchModel) -> [SearchAsset] {
        guard model != .vision else { return [] }
        let dictionary = SearchAsset(name: model == .small ? "small.json" : "medium.json", bytes: 112373,
                                     digest: "b50d01361bea9087ccb896a6381c1a8334e2af14ae0f1036571bd06cdc3832bf")
        let mobileDetector = SearchAsset(name: "det.onnx", bytes: 4826518,
                                        digest: "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d")
        let mediumDetector = SearchAsset(name: "medium-det.onnx", bytes: 62032837,
                                        digest: "eb13b44b25bb36f89528b68720af8a61d9cf381176107f465db1757b65d086e1")
        let small = SearchAsset(name: "small.onnx", bytes: 21159378,
                                digest: "5435fd747c9e0efe15a96d0b378d5bd157e9492ed8fd80edf08f30d02fa24634")
        let medium = SearchAsset(name: "medium.onnx", bytes: 76554979,
                                 digest: "9c09abf0957f7968c7586464b7397b84ad2387a0497a351af40e9acc71b673ba")
        if model == .quality { return [dictionary, mediumDetector, medium, small] }
        return [dictionary, mobileDetector, model == .small ? small : medium]
    }

    func verified(_ file: URL) throws -> Bool {
        guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == bytes else { return false }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let chunk = try reader.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try SearchModel.checkPower()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == digest
    }

    /// Only the sequential public-file loop owns these sessions; each installation starts empty.
    struct DownloadSessions {
        private var originSession: URLSession?
        private var mirrorSession: URLSession?

        mutating func session(upstream: Bool) -> URLSession {
            if let existing = upstream ? originSession : mirrorSession { return existing }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 300
            config.timeoutIntervalForRequest = upstream ? 15 : 45
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.urlCache = nil
            // File-specific redirect decisions and download callbacks are bound to each task below.
            // The session-level fallback declines redirects; it has no credentials or file state.
            let result = URLSession(configuration: config, delegate: CloudTransport(), delegateQueue: nil)
            if upstream { originSession = result } else { mirrorSession = result }
            return result
        }

        func invalidate() {
            originSession?.invalidateAndCancel()
            mirrorSession?.invalidateAndCancel()
        }
    }

    static func download(_ model: SearchModel, recognitionOnly: Bool = false, source: OCRAssetSource = .automatic,
                         progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        guard model != .vision else { return }
        progress(SearchTransfer(phase: .checking))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let assets = suite(model).enumerated().compactMap { recognitionOnly && $0.offset == 1 ? nil : $0.element }
        let files = try assets.filter { try !$0.verified($0.url) }
        guard !files.isEmpty else { return }
        switch source {
        case .apple:
            try await OCRManagedPacks.shared.install(files, progress: progress)
            return
        case .automatic where OCRPackCatalog.requested:
            let catalog = OCRPackCatalog.current
            let available = files.allSatisfy { catalog?.version(for: $0) != nil }
            throw SearchModelError.chooseSource(appleAvailable: available)
        case .automatic, .existing: break
        }
        var sessions = DownloadSessions()
        defer { sessions.invalidate() }
        var total = files.reduce(0) { $0 + ($1.upstream?.bytes ?? $1.bytes) }
        var base = 0
        for file in files {
            try SearchModel.checkPower()
            if let origin = file.upstream {
                do {
                    try await file.fetch(session: sessions.session(upstream: true), origin: origin, base: base, total: total, progress: progress)
                    base += origin.bytes
                    continue
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try SearchModel.checkPower()
                    // A CDN/network/integrity failure can retry only the same
                    // pinned asset from the original first-party mirror.
                    guard error is URLError || error is SearchModelError else { throw error }
                    total += file.bytes - origin.bytes
                }
            }
            try await file.fetch(session: sessions.session(upstream: false), origin: nil, base: base, total: total, progress: progress)
            base += file.bytes
        }
    }

    /// URLSession owns its location only until the delegate returns. If the
    /// consumer already cancelled and cleaned its unique target, a late
    /// callback must not leave a new orphan in the model cache.
    static func stageDownload(_ location: URL, at target: URL,
                              continuation: AsyncThrowingStream<Void, Error>.Continuation) throws {
        try FileManager.default.moveItem(at: location, to: target)
        if case .terminated = continuation.yield(()) {
            try FileManager.default.removeItem(at: target)
        }
    }

    private func fetch(session: URLSession, origin: Origin?, base: Int, total: Int,
                       progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        guard let remote = origin?.url ?? URL(string: "https://miles.bar/write/search-v1/" + name) else {
            throw SearchModelError.invalid
        }
        let expected = origin?.bytes ?? bytes
        let part = Self.directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: part) }
        let (events, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let handler = ModelDownload(target: part, expected: expected, upstream: origin != nil, progress: { count, rate in
            progress(SearchTransfer(phase: .downloading, received: base + count, total: total, bytesPerSecond: rate))
        }, continuation: continuation)
        let task = session.downloadTask(with: remote)
        task.delegate = handler
        defer { task.cancel() }
        continuation.onTermination = { _ in task.cancel() }
        progress(SearchTransfer(phase: .downloading, received: base, total: total))
        task.resume()
        for try await _ in events {}
        try SearchModel.checkPower()
        let size = try part.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == expected else { throw SearchModelError.integrity }
        progress(SearchTransfer(phase: .verifying, received: base + expected, total: total))
        if let hash = origin?.yamlHash {
            let converted = try Self.canonicalDictionary(Data(contentsOf: part), hash: hash)
            try converted.write(to: part, options: .atomic)
        }
        guard try verified(part) else { throw SearchModelError.integrity }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: part)
        } else {
            try FileManager.default.moveItem(at: part, to: url)
        }
    }
}

/// One instance per file. The lock covers only counters, never network callbacks,
/// the filesystem, or the progress observer.
private final class ModelDownload: NSObject, URLSessionDownloadDelegate {
    private struct Counters: Sendable {
        var meter = SearchTransferMeter()
        var redirectsRemaining = 4
    }
    let target: URL
    let expected: Int
    let progress: @Sendable (Int, Double) -> Void
    let continuation: AsyncThrowingStream<Void, Error>.Continuation
    private let counters = OSAllocatedUnfairLock(initialState: Counters())
    private let upstream: Bool

    init(target: URL, expected: Int, upstream: Bool, progress: @escaping @Sendable (Int, Double) -> Void,
         continuation: AsyncThrowingStream<Void, Error>.Continuation) {
        self.target = target
        self.expected = expected
        self.upstream = upstream
        self.progress = progress
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard upstream, let url = request.url, SearchAsset.permitsRedirect(url),
              counters.withLock({ state in
                  guard state.redirectsRemaining > 0 else { return false }
                  state.redirectsRemaining -= 1
                  return true
              }) else {
            completionHandler(nil)
            return
        }
        completionHandler(URLRequest(url: url))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > expected {
            continuation.finish(throwing: SearchModelError.integrity)
            downloadTask.cancel()
        } else if let rate = counters.withLock({ $0.meter.sample(Int(totalBytesWritten), at: ProcessInfo.processInfo.systemUptime) }) {
            progress(Int(totalBytesWritten), rate)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw SearchModelError.unavailable }
            try SearchAsset.stageDownload(location, at: target, continuation: continuation)
        } catch { continuation.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation.finish(throwing: error)
    }
}

// One cancellable preparation task shared by Settings, Search and the board.
@MainActor
final class DocumentOCR: ObservableObject {
    static let shared = DocumentOCR()
    @Published private(set) var transfer: SearchTransfer?
    @Published private(set) var error: String?
    @Published private(set) var ready = false
    @Published var retry = 0
    private var request = UUID()
    @Published private(set) var appleChoice: Bool?
    private var selection: (source: OCRAssetSource, model: SearchModel, images: Bool)?

    func choose(_ source: OCRAssetSource) {
        guard let appleChoice, source == .existing || (source == .apple && appleChoice) else { return }
        selection = (source, InkOptions.model, InkOptions.images)
        self.appleChoice = nil
        retry += 1
    }

    func stop() {
        selection = nil
        appleChoice = nil
        request = UUID()
        transfer = nil
        ready = false
        error = nil
    }

    func failedToClear() {
        error = searchText("无法清除索引，请重试。")
    }

    func start() async {
        let target = InkOptions.model, images = InkOptions.images
        let choice = selection
        let source: OCRAssetSource = choice?.model == target && choice?.images == images ? (choice?.source ?? .automatic) : .automatic
        selection = nil
        appleChoice = nil
        let id = UUID()
        request = id
        ready = false
        error = nil
        transfer = SearchTransfer(phase: .checking)
        defer { if id == request { transfer = nil } }
        do {
            try await BoardSearchIndex.shared.prepare(target, source: source, includesImages: images) { value in
                Task { @MainActor in
                    if self.request == id && self.transfer != nil { self.transfer = value }
                }
            }
            try Task.checkCancellation()
            if id == request { ready = true }
        } catch {
            guard id == request && !Task.isCancelled else { return }
            if let error = error as? SearchModelError, case let .chooseSource(available) = error {
                appleChoice = available
            } else if source == .apple {
                appleChoice = true
            }
            self.error = error.localizedDescription
        }
    }
}

struct DocumentOCRStatus: View {
    @ObservedObject private var model = DocumentOCR.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if InkOptions.enabled {
                if #available(iOS 27.0, *) {
                    Label("Apple PencilKit", systemImage: "pencil.and.scribble")
                } else {
                    Label("Apple Vision", systemImage: "pencil.and.scribble")
                }
                if InkOptions.mode == "google" {
                    Label("Google ML Kit Digital Ink", systemImage: "character.textbox")
                }
            }
            if InkOptions.model != .vision {
                let title = InkOptions.images ? InkOptions.model.title : "PP-OCRv6 " + InkOptions.model.rawValue.capitalized
                Label(title, systemImage: model.ready ? "checkmark.circle" : "doc.viewfinder")
            }
            if let transfer = model.transfer { SearchTransferView(transfer: transfer) }
            if let issue = model.error {
                Text(issue).foregroundStyle(.secondary)
                if let apple = model.appleChoice {
                    if apple { Button(searchText("从 Apple 下载")) { model.choose(.apple) } }
                    Button(searchText("从原模型来源下载")) { model.choose(.existing) }
                } else {
                    Button(searchText("重新加载")) { model.retry += 1 }
                }
            }
        }.font(.subheadline)
    }
}

struct LocalSearchMaintenance: ViewModifier {
    let books: [Notebook]
    let locked: Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage("localOCR") private var enabled = false
    @AppStorage("lowPower") private var lowPower = false
    @ObservedObject private var model = DocumentOCR.shared
    @AppStorage("ocrCoreML") private var coreML = true
    @AppStorage("inkEngine") private var mode = "pencil"
    @AppStorage("imageOCR") private var images = false
    @AppStorage("inkInterval") private var interval = 30
    @AppStorage("inkPackRevision") private var packs = ""
    @ObservedObject private var scheduler = LocalWorkScheduler.shared
    @State private var attemptedRetry = 0
    private struct Request: Equatable {
        let enabled, active, suspended, coreML: Bool
        let retry: Int
        let mode: String, images: Bool, interval: Int, packs: String
    }

    func body(content: Content) -> some View {
        let request = Request(enabled: enabled || images, active: phase == .active && !locked,
                              suspended: lowPower || scheduler.systemRestricted || scheduler.busy, coreML: coreML, retry: model.retry,
                              mode: mode + (enabled ? "-ink" : ""), images: images, interval: interval, packs: packs)
        content
            .onChange(of: lowPower) { _, _ in scheduler.loadChanged() }
            .onChange(of: enabled || images) { _, on in
                if !on {
                    model.stop()
                    Task {
                        do { try await BoardSearchIndex.shared.disable() }
                        catch { model.failedToClear() }
                    }
                }
            }
            .task(id: request, priority: .utility) {
                if request.suspended {
                    model.stop()
                    await BoardSearchIndex.shared.retireEngine()
                    return
                }
                guard request.active && (request.enabled || mode == "small" || mode == "medium") else {
                    await BoardSearchIndex.shared.retireEngine()
                    return
                }
                // Native Vision has no engine to warm. Explicit retry/reconfigure
                // keeps the existing engine safety checks, not the speculative gate.
                if request.retry == attemptedRetry && InkOptions.model != .vision {
                    do { try await scheduler.checkpoint(.prefetch) } catch { return }
                }
                guard !Task.isCancelled else { return }
                attemptedRetry = request.retry
                await model.start()
            }
            .task(id: Job(request: request, books: books, ready: model.ready || model.error != nil), priority: .utility) {
                let worker = BoardSearchIndex.shared
                guard request.active else { return }
                try? await worker.prune(books, includeInk: enabled || images)
                guard request.enabled && !request.suspended && (model.ready || model.error != nil) else { return }
                do { try await Task.sleep(for: .seconds(InkOptions.interval)) } catch { return }
                for book in books where !book.archived {
                    guard !Task.isCancelled else { return }
                    await worker.warm(book)
                }
            }
    }

    private struct Job: Equatable {
        let request: Request
        let books: [Notebook]
        let ready: Bool
    }
}

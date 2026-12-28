import Foundation
import CryptoKit
import os

enum LiveVoicePack: String, CaseIterable, Sendable {
    case yue, base

    static let root = URL.applicationSupportDirectory.appending(path:"LiveVoices/v1",directoryHint:.isDirectory)
    private var marker: URL { Self.root.appending(path:rawValue + ".ready") }

    var files: [LiveVoiceFile] {
        LiveVoiceFile.catalog.filter { $0.group == rawValue || $0.group == "codec" }
    }
    var installed: Bool {
        FileManager.default.fileExists(atPath:marker.path) && !files.isEmpty && files.allSatisfy(\.present)
    }
    var missing: [LiveVoiceFile] { files.filter { !$0.present } }
    var remaining: Int { missing.reduce(0) { $0 + $1.bytes } }
    private var started: URL { Self.root.appending(path:rawValue + ".started") }
    var incomplete: Bool {
        FileManager.default.fileExists(atPath:started.path) && files.contains(where:\.present)
    }

    func install(progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        var root = Self.root
        let fm = FileManager.default
        guard files.contains(where:{ $0.group == rawValue }), files.contains(where:{ $0.group == "codec" }) else {
            throw URLError(.cannotParseResponse)
        }
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        try Data().write(to:started,options:.atomic)
        let pending = missing.sorted { $0.bytes > $1.bytes }
        let total = pending.reduce(0) { $0 + $1.bytes }
        let transfer = VoiceTransferMeter(total:total,report:progress)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        try await withThrowingTaskGroup(of:Void.self) { group in
            for (index,file) in pending.enumerated() {
                if index >= 4 { try await group.next() }
                try Task.checkCancellation()
                group.addTask { try await file.fetch(session:session,meter:transfer) }
            }
            try await group.waitForAll()
        }
        progress(SearchTransfer(phase:.verifying,received:total,total:total))
        // A previous cancelled download can have left complete files. Check those too.
        for file in files where !pending.contains(file) {
            do { try file.verify(file.location) }
            catch is CancellationError { throw CancellationError() }
            catch { try? fm.removeItem(at:file.location); throw error }
        }
        try Task.checkCancellation()
        try Data("v1".utf8).write(to:marker,options:.atomic)
        try? fm.removeItem(at:started)
    }

    func remove() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath:marker.path) { try fm.removeItem(at:marker) }
        if fm.fileExists(atPath:started.path) { try fm.removeItem(at:started) }
        let other: Self = self == .base ? .yue : .base
        let sharedInUse = other.installed || other.files.contains { $0.group == other.rawValue && $0.present }
        for file in files where file.group != "codec" || !sharedInUse {
            if fm.fileExists(atPath:file.location.path) { try fm.removeItem(at:file.location) }
        }
    }
}

struct LiveVoiceFile: Decodable, Equatable, Sendable {
    let group, name, digest: String
    let bytes: Int
    static let catalog: [Self] = {
        guard let url = Bundle.main.url(forResource:"LiveVoiceAssets",withExtension:"json"),
              let data = try? Data(contentsOf:url) else { return [] }
        return (try? JSONDecoder().decode([LiveVoiceFile].self,from:data)) ?? []
    }()
    var location: URL { LiveVoicePack.root.appending(path:group).appending(path:name) }
    var present: Bool { (try? location.resourceValues(forKeys:[.fileSizeKey]).fileSize) == bytes }

    func verify(_ file: URL) throws {
        guard try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == bytes else { throw URLError(.badServerResponse) }
        let reader = try FileHandle(forReadingFrom:file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let data = try reader.read(upToCount:1024*1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data:data)
        }
        guard hash.finalize().map({ String(format:"%02x",$0) }).joined() == digest else {
            throw URLError(.cannotDecodeContentData)
        }
    }

    fileprivate func fetch(session: URLSession, meter: VoiceTransferMeter) async throws {
        let asset = group + "-" + name
        let base = "https://github.com/duyufansh2008/Goodnotebility/releases/download/live-voices-v1/"
        guard let url = URL(string:base + asset) else { throw URLError(.badURL) }
        let manager = FileManager.default
        try manager.createDirectory(at:location.deletingLastPathComponent(),withIntermediateDirectories:true)
        let part = manager.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? manager.removeItem(at:part) }
        let (events, completion) = AsyncThrowingStream<Void, Error>.makeStream()
        let handler = VoiceTransferDelegate(target:part,limit:bytes,completion:completion) {
            meter.update(asset,received:$0)
        }
        let task = session.downloadTask(with:url)
        task.delegate = handler
        defer { task.cancel() }
        completion.onTermination = { _ in task.cancel() }
        task.resume()
        for try await _ in events {}
        try Task.checkCancellation()
        try verify(part)
        try Task.checkCancellation()
        if manager.fileExists(atPath:location.path) {
            _ = try manager.replaceItemAt(location,withItemAt:part)
        } else { try manager.moveItem(at:part,to:location) }
        meter.update(asset,received:bytes)
    }
}

private final class VoiceTransferMeter: Sendable {
    struct State: Sendable {
        var counts = [String:Int]()
        var meter = SearchTransferMeter()
    }
    let state = OSAllocatedUnfairLock(initialState:State())
    let total: Int
    let report: @Sendable (SearchTransfer) -> Void

    init(total: Int,report: @escaping @Sendable (SearchTransfer) -> Void) {
        self.total = total
        self.report = report
    }
    func update(_ key: String,received: Int) {
        let snapshot = state.withLock { state -> SearchTransfer? in
            state.counts[key] = received
            let bytes = state.counts.values.reduce(0,+)
            guard let rate = state.meter.sample(bytes,at:ProcessInfo.processInfo.systemUptime) else { return nil }
            return SearchTransfer(phase:.downloading,received:bytes,total:total,bytesPerSecond:rate)
        }
        if let snapshot { report(snapshot) }
    }
}

private final class VoiceTransferDelegate: NSObject, URLSessionDownloadDelegate {
    let target: URL
    let limit: Int
    let completion: AsyncThrowingStream<Void,Error>.Continuation
    let update: @Sendable (Int) -> Void
    init(target: URL,limit: Int,completion: AsyncThrowingStream<Void,Error>.Continuation,
         update: @escaping @Sendable (Int) -> Void) {
        self.target = target
        self.limit = limit
        self.completion = completion
        self.update = update
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              (url.port ?? 443) == 443, let host = url.host?.lowercased(),
              ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(host)
        else { completionHandler(nil); return }
        completionHandler(URLRequest(url:url))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit {
            completion.finish(throwing:URLError(.dataLengthExceedsMaximum))
            downloadTask.cancel()
        } else { update(Int(totalBytesWritten)) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            try SearchAsset.stageDownload(location,at:target,continuation:completion)
        } catch { completion.finish(throwing:error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completion.finish(throwing:error)
    }
}

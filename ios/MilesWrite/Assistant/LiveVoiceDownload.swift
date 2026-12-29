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
    var remaining: Int { missing.reduce(0) { $0 + $1.bytes - $1.resumed } }
    private var started: URL { Self.root.appending(path:rawValue + ".started") }
    var incomplete: Bool {
        FileManager.default.fileExists(atPath:started.path) && files.contains { $0.present || $0.resumed > 0 }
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
        let transfer = VoiceTransferMeter(total:total,baseline:pending.reduce(0) { $0 + $1.resumed },report:progress)
        for file in pending { transfer.update(file.group + "-" + file.name,received:file.resumed) }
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
        let sharedInUse = other.installed || other.files.contains { $0.group == other.rawValue && ($0.present || $0.resumed > 0) }
        for file in files where file.group != "codec" || !sharedInUse {
            if fm.fileExists(atPath:file.partial.path) { try fm.removeItem(at:file.partial) }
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

    // Only whole, range-checked chunks are committed to this digest's staging file.
    var partial: URL { location.deletingLastPathComponent().appending(path:digest + ".part") }
    var resumed: Int {
        let count = (try? partial.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        return count <= bytes ? count : 0
    }
    static func acceptsRange(_ header:String?, offset:Int, end:Int, total:Int, size:Int) -> Bool {
        offset >= 0 && end >= offset && end < total && size == end-offset+1 &&
            header == "bytes \(offset)-\(end)/\(total)"
    }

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
        let part = partial
        var offset = resumed
        if offset == 0 { try Data().write(to:part,options:.atomic) }
        while offset < bytes {
            try Task.checkCancellation()
            let end = min(bytes-1,offset+4*1024*1024-1)
            let start = offset
            let range = "bytes=\(start)-\(end)"
            let handler = VoiceTransferDelegate(limit:bytes,range:range) {
                meter.update(asset,received:min(self.bytes,start+$0))
            }
            var request = URLRequest(url:url)
            request.setValue(range,forHTTPHeaderField:"Range")
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            let (chunk,response) = try await session.download(for:request,delegate:handler)
            defer { try? manager.removeItem(at:chunk) }
            try Task.checkCancellation()
            let size = try chunk.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 200 && size == bytes {
                // A CDN that ignores Range can still supply a complete verified file.
                try verify(chunk)
                _ = try manager.replaceItemAt(part,withItemAt:chunk)
                offset = bytes
            } else {
                guard http.statusCode == 206,
                      Self.acceptsRange(http.value(forHTTPHeaderField:"Content-Range"),offset:start,
                                        end:end,total:bytes,size:size) else { throw URLError(.badServerResponse) }
                let output = try FileHandle(forWritingTo:part)
                defer { try? output.close() }
                guard try output.seekToEnd() == UInt64(start) else { throw URLError(.cannotWriteToFile) }
                try output.write(contentsOf:Data(contentsOf:chunk))
                offset = end+1
            }
            meter.update(asset,received:offset)
        }
        do { try verify(part) }
        catch is CancellationError { throw CancellationError() }
        catch { try? manager.removeItem(at:part); throw error }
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

    let baseline:Int
    init(total: Int,baseline:Int,report: @escaping @Sendable (SearchTransfer) -> Void) {
        self.total = total
        self.baseline = baseline
        self.report = report
    }
    func update(_ key: String,received: Int) {
        let snapshot = state.withLock { state -> SearchTransfer? in
            state.counts[key] = received
            let bytes = state.counts.values.reduce(0,+)
            guard let rate = state.meter.sample(max(0,bytes-baseline),at:ProcessInfo.processInfo.systemUptime) else { return nil }
            return SearchTransfer(phase:.downloading,received:bytes,total:total,bytesPerSecond:rate)
        }
        if let snapshot { report(snapshot) }
    }
}

private final class VoiceTransferDelegate: NSObject, URLSessionDownloadDelegate {
    let limit: Int
    let range: String
    let update: @Sendable (Int) -> Void
    init(limit:Int,range:String,update:@escaping @Sendable (Int) -> Void) {
        self.limit = limit
        self.range = range
        self.update = update
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              (url.port ?? 443) == 443, let host = url.host?.lowercased(),
              ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(host)
        else { completionHandler(nil); return }
        var next = URLRequest(url:url)
        next.setValue(range,forHTTPHeaderField:"Range")
        next.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        completionHandler(next)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit {
            downloadTask.cancel()
        } else { update(Int(totalBytesWritten)) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

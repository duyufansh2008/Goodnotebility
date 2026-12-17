import CryptoKit
import Foundation

/// A local protocol rehearsal, not a Google Drive file type. Canonical wire framing for explicit V2 backups.
enum DriveV2Lab {
    enum Failure: Error { case invalid, unsupported, wrongScope, missing, damaged, database }
    static let chunkSize = 256 * 1024
    static let maxSize = 16 * 1024 * 1024
    static let maxManifest = 3 * 1024
    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// Caller supplies a private, already-authorized subject, never one read from a manifest.
    struct Scope: Equatable {
        let owner: Data
        let book: UUID

        init(subject: String, book: UUID) throws {
            guard !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  subject.utf8.count <= 512 else { throw Failure.invalid }
            owner = DriveV2Lab.digest(Data(("mw-drive-v2-lab-owner:" + subject).utf8))
            self.book = book
        }

        fileprivate var binding: Data {
            var data = owner
            data.append(contentsOf: book.uuidString.lowercased().utf8)
            return data
        }
        var folderName: String {
            "MWDriveV2Lab-" + DriveV2Lab.digest(binding).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct Manifest {
        let parent: Data?
        let length: Int
        let body: Data
        let chunks: [Data]

        // Canonical, bounded framing. No external names, offsets, paths, metadata or deletes.
        private static let header = Data([0x4d, 0x57, 0x44, 0x4c, 2])
        func encode(scope: Scope) -> Data {
            var out = Self.header
            out.append(scope.binding)
            out.append(parent == nil ? 0 : 1)
            if let parent { out.append(parent) }
            let count = UInt32(length)
            for shift in [24, 16, 8, 0] { out.append(UInt8(truncatingIfNeeded: count >> shift)) }
            out.append(body)
            for chunk in chunks { out.append(chunk) }
            return out
        }

        static func decode(_ data: Data, scope: Scope) throws -> Self {
            guard data.count <= maxManifest else { throw Failure.invalid }
            var cursor = data.startIndex
            func take(_ n: Int) throws -> Data {
                guard n <= data.endIndex - cursor else { throw Failure.invalid }
                defer { cursor += n }
                return data.subdata(in: cursor..<(cursor + n))
            }
            guard try take(header.count) == header else { throw Failure.unsupported }
            guard try take(scope.binding.count) == scope.binding else { throw Failure.wrongScope }
            let flag = try take(1)
            guard flag == Data([0]) || flag == Data([1]) else { throw Failure.invalid }
            let parent = flag == Data([1]) ? try take(32) : nil
            let length = try take(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= maxSize else { throw Failure.invalid }
            let body = try take(32)
            let count = (length + chunkSize - 1) / chunkSize
            guard data.endIndex - cursor == count * 32 else { throw Failure.invalid }
            var chunks = [Data]()
            for _ in 0..<count { chunks.append(try take(32)) }
            let manifest = Self(parent: parent, length: length, body: body, chunks: chunks)
            // A shared hash cannot represent two different reference lengths.
            var known = [Data: Int]()
            for (i, hash) in chunks.enumerated() {
                let n = manifest.length(at: i)
                if let old = known[hash], old != n { throw Failure.invalid }
                known[hash] = n
            }
            return manifest
        }
        func length(at index: Int) -> Int { min(chunkSize, length - index * chunkSize) }
    }

    /// The caller owns these bounded, opaque snapshot bytes; this never opens a notebook or a path.
    struct Packet {
        let descriptor: Data
        let revision: Data
        let payloads: [Data: Data]

        init(snapshot: Data, scope: Scope, parent: Data? = nil) throws {
            guard !snapshot.isEmpty, snapshot.count <= maxSize, parent == nil || parent?.count == 32
            else { throw Failure.invalid }
            var refs = [Data]()
            var parts = [Data: Data]()
            for i in stride(from: 0, to: snapshot.count, by: chunkSize) {
                let start = snapshot.startIndex + i
                let bytes = snapshot.subdata(in: start..<(start + min(chunkSize, snapshot.count - i)))
                let hash = DriveV2Lab.digest(bytes)
                refs.append(hash)
                parts[hash] = bytes
            }
            descriptor = Manifest(parent: parent, length: snapshot.count, body: DriveV2Lab.digest(snapshot),
                                  chunks: refs).encode(scope: scope)
            revision = DriveV2Lab.digest(descriptor)
            payloads = parts
        }
    }
}

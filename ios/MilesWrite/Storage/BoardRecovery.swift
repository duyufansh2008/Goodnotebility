import Foundation
import Darwin

extension BoardStore {
    /// Publish already-encoded recovery files without overwriting any name. A
    /// staging hard link stays alive until the shelf index has actually committed;
    /// it proves which exact files can be removed on an ordinary failure.
    func publishFreshRecovery<T>(from staged: BoardStore, clipDigests: Set<String>,
                                 commitIndex: () throws -> T) throws -> T {
        guard let bookID, staged.bookID == bookID, staged.url != url,
              url.lastPathComponent == bookID.uuidString + ".mwpk",
              staged.url.lastPathComponent == url.lastPathComponent, !clipDigests.isEmpty,
              clipDigests.allSatisfy({ $0.utf8.count == 64 && $0.allSatisfy({ $0.isASCII && $0.isHexDigit }) }) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let parent = Darwin.open(url.deletingLastPathComponent().path, flags)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(parent) }
        let folder = audioFolder.lastPathComponent
        // Pin the empty directory while it is still inside private staging.
        // An open/stat failure cannot strand even an empty folder in the library.
        let claim = staged.url.deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: claim, withIntermediateDirectories: false, attributes: [
            .posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUnlessOpen
        ])
        let audio = Darwin.open(claim.path, flags)
        guard audio >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.close(audio) }
        var claimed = stat()
        guard Darwin.fstat(audio, &claimed) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        // POSIX rename would replace an existing empty directory. Refuse every
        // existing name (including symlinks), or fail without publishing it.
        guard Darwin.renameatx_np(AT_FDCWD, claim.path, parent, folder, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        func ownsFolder() -> Bool {
            var current = stat()
            return Darwin.fstatat(parent, folder, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                current.st_mode & S_IFMT == S_IFDIR && current.st_dev == claimed.st_dev && current.st_ino == claimed.st_ino
        }
        var linked: [(source: URL, directory: Int32, name: String)] = []
        func install(_ source: URL, at directory: Int32, name: String) throws {
            var file = stat()
            guard Darwin.lstat(source.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else {
                throw CocoaError(.fileReadUnknown)
            }
            guard Darwin.linkat(AT_FDCWD, source.path, directory, name, 0) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            linked.append((source, directory, name))
        }
        do {
            for digest in clipDigests {
                let name = digest + ".m4a"
                try install(staged.audioFolder.appending(path: name), at: audio, name: name)
            }
            try install(staged.url, at: parent, name: url.lastPathComponent)
            guard ownsFolder() else { throw CocoaError(.fileWriteNoPermission) }
            return try commitIndex()
        } catch {
            for item in linked.reversed() {
                var ours = stat(), current = stat()
                if Darwin.lstat(item.source.path, &ours) == 0,
                   Darwin.fstatat(item.directory, item.name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   current.st_mode & S_IFMT == S_IFREG, ours.st_dev == current.st_dev, ours.st_ino == current.st_ino {
                    _ = Darwin.unlinkat(item.directory, item.name, 0)
                }
            }
            // Never recursively delete app data. Unknown items or a replaced
            // folder remain untouched; the original error is always preserved.
            if ownsFolder() { _ = Darwin.unlinkat(parent, folder, AT_REMOVEDIR) }
            throw error
        }
    }
}

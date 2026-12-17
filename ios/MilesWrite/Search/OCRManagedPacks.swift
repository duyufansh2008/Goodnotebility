import CryptoKit
import Foundation
#if MW_APPLE_HOSTED_OCR && compiler(>=6.2) && canImport(BackgroundAssets) && canImport(System)
import BackgroundAssets
import System
#endif

enum OCRAssetSource: Sendable { case automatic, apple, existing }

/// Release configuration is read exclusively from the signed app; neither remote metadata
/// nor preferences can introduce a file, an origin or a digest.
struct OCRPackCatalog: Decodable, Sendable {
    let teamID: String
    let versions: [String: Int]
    static let group = "group.bar.miles.MilesWrite"

    static func packID(_ asset: SearchAsset) -> String {
        "ocr-v1-" + asset.name.replacingOccurrences(of: ".", with: "-")
    }
    static let pins: [SearchAsset] = {
        var seen = Set<String>()
        return SearchModel.allCases.flatMap { SearchAsset.suite($0) }.filter { seen.insert($0.name).inserted }
    }()
    func valid(for team: String) -> Bool {
        let ascii = Array(team.utf8)
        guard ascii.count == 10, ascii.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              team == teamID, !versions.isEmpty else { return false }
        let known = Set(Self.pins.map(Self.packID))
        return versions.allSatisfy { known.contains($0.key) && $0.value > 0 }
    }
    func version(for asset: SearchAsset) -> Int? {
        guard Self.pins.contains(where: { $0.name == asset.name && $0.bytes == asset.bytes && $0.digest == asset.digest }) else { return nil }
        return versions[Self.packID(asset)]
    }
    static let requested = Bundle.main.object(forInfoDictionaryKey: "MWEnableManagedOCR") as? Bool == true
    static let current: Self? = {
        #if MW_APPLE_HOSTED_OCR && compiler(>=6.2) && canImport(BackgroundAssets) && canImport(System)
        let app = Bundle.main
        guard #available(iOS 26.0, *), requested,
              app.object(forInfoDictionaryKey: "BAHasManagedAssetPacks") as? Bool == true,
              app.object(forInfoDictionaryKey: "BAUsesAppleHosting") as? Bool == true,
              app.object(forInfoDictionaryKey: "BAAppGroupID") as? String == group,
              let team = app.object(forInfoDictionaryKey: "MWOCRTeamID") as? String,
              let embedded = app.builtInPlugInsURL?.appending(path: "OCRPackDownloader.appex"),
              let ext = Bundle(url: embedded), let appID = app.bundleIdentifier,
              ext.bundleIdentifier == appID + ".OCRPackDownloader",
              ext.object(forInfoDictionaryKey: "MWOCRTeamID") as? String == team,
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil,
              let manifest = app.url(forResource: "OCRPackCatalog", withExtension: "plist"),
              let size = try? manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...16_384).contains(size),
              let data = try? Data(contentsOf: manifest), let catalog = try? PropertyListDecoder().decode(Self.self, from: data),
              catalog.valid(for: team) else { return nil }
        return catalog
        #else
        return nil
        #endif
    }()
}

/// The one staging slot lives on the destination volume. Never install more than the pinned
/// bytes, even if an archive contains trailing data. A killed import is reclaimed on retry.
enum OCRPackStaging {
    static func install(_ input: FileHandle, asset: SearchAsset, in folder: URL) throws {
        let fm = FileManager.default, slot = folder.appending(path: ".ocr-managed.part")
        if fm.fileExists(atPath: slot.path) { try fm.removeItem(at: slot) }
        try Data().write(to: slot, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: slot) }
        let writer = try FileHandle(forWritingTo: slot)
        defer { try? writer.close() }
        var hash = SHA256(), count = 0
        while true {
            try SearchModel.checkPower()
            guard let data = try input.read(upToCount: min(256 * 1024, asset.bytes - count + 1)), !data.isEmpty else { break }
            guard data.count <= asset.bytes - count else { throw SearchModelError.integrity }
            hash.update(data: data)
            try writer.write(contentsOf: data)
            count += data.count
        }
        guard count == asset.bytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == asset.digest else {
            throw SearchModelError.integrity
        }
        try writer.close()
        try SearchModel.checkPower()
        let target = folder.appending(path: asset.name)
        if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: slot) }
        else { try fm.moveItem(at: slot, to: target) }
    }
}

actor OCRManagedPacks {
    static let shared = OCRManagedPacks()
    private var busy = false
    func install(_ assets: [SearchAsset], progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        #if MW_APPLE_HOSTED_OCR && compiler(>=6.2) && canImport(BackgroundAssets) && canImport(System)
        guard #available(iOS 26.0, *), let catalog = OCRPackCatalog.current, !busy,
              assets.allSatisfy({ catalog.version(for: $0) != nil }) else { throw SearchModelError.unavailable }
        busy = true
        defer { busy = false }
        let manager = AssetPackManager.shared
        for asset in assets {
            try SearchModel.checkPower()
            let id = OCRPackCatalog.packID(asset)
            progress(SearchTransfer(phase: .checking))
            let pack = try await manager.assetPack(withID: id)
            guard pack.id == id, pack.version == catalog.versions[id], pack.downloadSize > 0,
                  pack.downloadSize <= asset.bytes + 1_048_576 else { throw SearchModelError.integrity }
            // Do not start a new transfer after the owner cancelled while fetching metadata.
            try SearchModel.checkPower()
            let cancellation = OCRPackCancellation()
            let events = manager.statusUpdates(forAssetPackWithID: id)
            let watcher = Task {
                for await event in events {
                    guard !Task.isCancelled else { return }
                    if case .downloading(_, let value) = event {
                        cancellation.register(value)
                        let fraction = value.fractionCompleted
                        guard fraction.isFinite else { continue }
                        let bytes = Int(min(1, max(0, fraction)) * Double(pack.downloadSize))
                        progress(SearchTransfer(phase: .managedDownload, received: bytes, total: pack.downloadSize))
                    }
                }
            }
            do {
                defer { watcher.cancel() }
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try await manager.ensureLocalAvailability(of: pack)
                } onCancel: { cancellation.cancel() }
                try SearchModel.checkPower()
                progress(SearchTransfer(phase: .verifying))
                let descriptor = try manager.descriptor(for: FilePath("search-v1/" + asset.name), searchingInAssetPackWithID: id)
                let reader = FileHandle(fileDescriptor: descriptor.rawValue, closeOnDealloc: false)
                defer { try? descriptor.close() }
                try OCRPackStaging.install(reader, asset: asset, in: SearchAsset.directory)
            } catch {
                // Remove only the specific OCR asset acquired for this operation.
                // Do not start a fallback transfer on error or cancellation.
                try? await manager.remove(assetPackWithID: id)
                throw error
            }
            // The normal OCR engine owns the verified cache; retaining the pack would
            // duplicate it and subscribe the user to background pack updates.
            try await manager.remove(assetPackWithID: id)
        }
        #else
        throw SearchModelError.unavailable
        #endif
    }
}

/// Progress can arrive immediately before or after the caller cancels.
private final class OCRPackCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var token: Progress?
    func register(_ p: Progress) {
        lock.lock()
        token = p
        let stop = cancelled
        lock.unlock()
        if stop { p.cancel() }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let p = token
        lock.unlock()
        p?.cancel()
    }
}

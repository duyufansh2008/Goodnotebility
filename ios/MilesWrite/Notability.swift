import CryptoKit
import PencilKit
import SwiftUI

enum Notability {
    static func board(_ data: Data, name: String) throws -> Board {
        guard !data.isEmpty, data.count <= Documents.maxBytes else { throw DocumentError.large }
        var pdf: Data?, objects: [Any] = []
        if name.lowercased().hasSuffix(".pdf") {
            pdf = data
        } else {
            let zip = try DocumentPackage(data)
            let sessions = zip.paths.filter { $0.split(separator: "/").last?.lowercased() == "session.plist" }
            let documents = zip.paths.filter { $0.lowercased().hasSuffix(".pdf") }
            guard sessions.count == 1, let session = sessions.first, documents.count <= 1 else { throw DocumentError.invalid }
            let bytes = try zip.read(session, limit: 48 * 1024 * 1024)
            // Read the object table as plain data. Never unarchive classes from Drive.
            guard let archive = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
                  let rows = archive["$objects"] as? [Any] else { throw DocumentError.invalid }
            objects = rows
            if let path = documents.first { pdf = try zip.read(path, limit: Documents.maxBytes) }
        }
        var board = Board()
        let origin = CGPoint(x: Board.size.width / 2, y: Board.size.height / 2)
        var scale: CGFloat = 1, height: CGFloat = 1, lastPage = 0, width: CGFloat = 574
        for case let row as [String: Any] in objects {
            if let number = row["pageWidthInDocumentCoordsKey"] as? NSNumber, (100...32768).contains(number.doubleValue) {
                width = CGFloat(number.doubleValue)
            }
        }
        if let pdf {
            var block = BoardBlock(kind: .pdf, title: String(name.prefix(255)), data: pdf)
            let sizes = try Documents.pageSizes(Documents.document(pdf))
            guard let first = sizes.first else { throw DocumentError.pdf }
            block.pdfSizes = sizes
            block.frame.origin = origin
            block.updatePDFFrame()
            guard block.valid else { throw DocumentError.pdf }
            board.blocks = [block]
            scale = first.width / width
            width = first.width
            height = first.height
            lastPage = sizes.count - 1
        }
        var strokes = [PKStroke](), total = 0
        for case let row as [String: Any] in objects where row["curvespoints"] != nil {
            guard let points = row["curvespoints"] as? Data, let sizes = row["curvesnumpoints"] as? Data,
                  let pens = row["curveswidth"] as? Data, let colors = row["curvescolors"] as? Data,
                  points.count % 8 == 0, sizes.count % 4 == 0, pens.count == sizes.count, colors.count == sizes.count
            else { throw DocumentError.invalid }
            total += points.count / 8
            guard total <= 1_500_000, strokes.count + sizes.count / 4 <= 100_000 else { throw DocumentError.large }
            func number(_ bytes: Data, _ i: Int) -> UInt32 {
                bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            }
            var offset = 0
            for i in stride(from: 0, to: sizes.count, by: 4) {
                try Task.checkCancellation()
                let n = Int(number(sizes, i)), pen = CGFloat(Float(bitPattern: number(pens, i)))
                guard n > 0, offset + n * 8 <= points.count, pen.isFinite, pen > 0 else { throw DocumentError.invalid }
                let size = min(48, max(0.6, pen)) * scale
                let light = colors[i] > 235 && colors[i+1] > 235 && colors[i+2] > 235
                let color = light ? UIColor(inkHex: "#20242a") : UIColor(red: CGFloat(colors[i]) / 255,
                    green: CGFloat(colors[i+1]) / 255, blue: CGFloat(colors[i+2]) / 255, alpha: 1)
                let ink = PKInk(colors[i+3] < 200 ? .marker : .pen, color: color)
                var path = [PKStrokePoint]()
                path.reserveCapacity(n)
                for j in 0..<n {
                    let x = CGFloat(Float(bitPattern: number(points, offset))) * scale
                    let y = CGFloat(Float(bitPattern: number(points, offset+4))) * scale
                    guard abs(x) < 1e7, abs(y) < 1e7, height > 0 else { throw DocumentError.invalid }
                    let page = min(CGFloat(lastPage), max(0, floor(y / height)))
                    let location = CGPoint(x: origin.x + x, y: origin.y + y + page * 16)
                    path.append(PKStrokePoint(location: location, timeOffset: Double(j) * 0.008,
                        size: CGSize(width: size, height: size), opacity: 1, force: 0.6, azimuth: 0, altitude: .pi/2))
                    offset += 8
                }
                strokes.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: path, creationDate: Date())))
            }
            guard offset == points.count else { throw DocumentError.invalid }
        }
        guard !strokes.isEmpty || pdf != nil else { throw DocumentError.unsupported }
        board.drawing = PKDrawing(strokes: strokes)
        board.center = CGPoint(x: origin.x + width/2, y: origin.y + 300)
        board.zoom = 0.55
        return board
    }
}

extension CloudDrive {
    struct Backup: Decodable {
        let id, name, mimeType: String
        let modifiedTime, size, sha256Checksum: String?
    }

    func backups() async throws -> [Backup] {
        struct Page: Decodable {
            let files: [Backup]
            let nextPageToken: String?
            let incompleteSearch: Bool?
        }
        let folder = "application/vnd.google-apps.folder"
        var folders = [""], files = [Backup](), seen = Set<String>(), index = 0
        while index < folders.count {
            let id = folders[index]
            index += 1
            let query = id.isEmpty ? "mimeType = '\(folder)' and name = 'Notability'" : "'\(id)' in parents"
            var next: String?, tokens = Set<String>()
            repeat {
                var parts = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
                parts.queryItems = [
                    URLQueryItem(name: "spaces", value: "drive"),
                    URLQueryItem(name: "q", value: "trashed = false and " + query),
                    URLQueryItem(name: "pageSize", value: "1000"),
                    URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name,mimeType,size,modifiedTime,sha256Checksum)")
                ]
                if let next { parts.queryItems?.append(URLQueryItem(name: "pageToken", value: next)) }
                guard let url = parts.url else { throw CloudFailure.invalid }
                let (data, _) = try await transfer(url)
                let page = try JSONDecoder().decode(Page.self, from: data)
                guard page.incompleteSearch != true else { throw CloudFailure.transient }
                for file in page.files where seen.insert(file.id).inserted {
                    guard file.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else { throw CloudFailure.invalid }
                    if file.mimeType == folder { folders.append(file.id) }
                    else if !id.isEmpty && ["pdf", "note"].contains((file.name as NSString).pathExtension.lowercased()) {
                        files.append(file)
                    }
                }
                next = page.nextPageToken
                if let next, !tokens.insert(next).inserted { throw CloudFailure.invalid }
            } while next != nil
        }
        return files
    }

    func downloadNote(_ file: Backup) async throws -> Board {
        guard let size = Int(file.size ?? ""), (1...Documents.maxBytes).contains(size),
              let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media") else { throw DocumentError.large }
        let (data, _) = try await transfer(url, downloadSize: size)
        guard data.count == size else { throw CloudFailure.invalid }
        if let hash = file.sha256Checksum {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == hash else { throw CloudFailure.invalid }
        }
        return try Notability.board(data, name: file.name)
    }
}

struct NotabilityButton: View {
    @ObservedObject var account: CloudAccount
    @ObservedObject var library: Library
    @State private var status = ""
    @State private var active = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    run(disconnect: false)
                } label: {
                    Label("同步 Notability", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                if account.notability {
                    Button("断开连接") { run(disconnect: true) }.font(.footnote)
                }
            }.disabled(account.working || active)
            if status.isEmpty {
                Text("从 Google Drive 的 Notability 文件夹导入 PDF 和 .note 手写笔迹")
            } else { Text(status) }
        }
        .font(.subheadline)
        .onChange(of: account.subject) { _, _ in status = "" }
    }

    private func run(disconnect: Bool) {
        active = true
        let owner = account.subject
        Task { @MainActor in
            defer { active = false }
            await account.perform {
                guard account.subject == owner else { throw CloudFailure.identity }
                if disconnect {
                    try await account.disconnectNotes()
                    status = String(localized: "已断开 Notability 连接，已导入的画板仍然保留")
                } else { try await sync() }
            }
            if owner != account.subject { status = "" }
            else if !account.message.isEmpty { status = account.message }
        }
    }

    @MainActor
    private func sync() async throws {
        status = String(localized: "正在检查 Google Drive 中的 Notability 备份…")
        var data = try await account.request("notability-token", method: "POST")
        if !account.notability || (try? JSONDecoder().decode(CloudDrive.Grant.self, from: data)) == nil {
            try await account.google(notes: true)
            data = try await account.request("notability-token", method: "POST")
        }
        let grant = try JSONDecoder().decode(CloudDrive.Grant.self, from: data)
        let drive = CloudDrive(account: account, grant: grant, generation: account.generation, interactive: false, notes: true)
        let files = try await drive.backups()
        if files.isEmpty {
            status = String(localized: "未找到备份，请检查 Google Drive 的 Notability 文件夹")
            return
        }
        var imported = 0, skipped = 0, errors = [String]()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            guard account.acceptsDrive(subject: grant.subject, generation: drive.generation, notes: true) else { throw CloudFailure.identity }
            guard let version = file.sha256Checksum ?? file.modifiedTime else { errors.append(file.name); continue }
            let source = file.id + ":" + version
            if library.books.contains(where: { $0.notabilitySource == source }) { skipped += 1; continue }
            status = String(format: String(localized: "正在导入 %lld/%lld · %@"), index+1, files.count, file.name)
            do {
                let board = try await drive.downloadNote(file)
                try Task.checkCancellation()
                guard account.acceptsDrive(subject: grant.subject, generation: drive.generation, notes: true) else { throw CloudFailure.identity }
                try library.importNote(board, title: file.name, source: source)
                imported += 1
            } catch is CancellationError { throw CancellationError() }
            catch CloudFailure.identity { throw CloudFailure.identity }
            catch { errors.append(file.name) }
        }
        status = String(format: String(localized: "已导入 %lld 份，跳过 %lld 份，失败 %lld 份"), imported, skipped, errors.count)
        if !errors.isEmpty {
            status += " · " + errors.prefix(3).joined(separator: "、") + " · " + String(localized: "请检查文件大小或尝试 PDF 备份")
        }
    }
}

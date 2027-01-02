import Foundation

/// An in-memory preview of one selected Drive folder. Never saved in a notebook.
struct NotabilityImportPlan {
    struct Group: Identifiable {
        let id: String
        let title: String
        let files: [CloudDrive.Backup]
    }

    let rootID: String
    let files: [CloudDrive.LocatedBackup]
    let groups: [Group]

    init(rootID: String, files: [CloudDrive.LocatedBackup]) {
        self.rootID = rootID
        self.files = files
        let grouped = Dictionary(grouping: files, by: \.folderID)
        let rows = grouped.map { id, files in
            let path = files.first?.relativePath ?? []
            let title = path.isEmpty ? String(localized: "所选文件夹", table: "Documents") : path.joined(separator: " / ")
            return Group(id: id, title: title, files: files.map(\.file))
        }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let names = Dictionary(grouping: rows, by: \.title)
        var seen: [String: Int] = [:]
        var used = Set(rows.map(\.title))
        self.groups = rows.map { group in
            if (names[group.title]?.count ?? 0) < 2 { return group }
            var number = seen[group.title] ?? 0
            var title: String
            repeat {
                number += 1
                title = group.title + " (\(number))"
            } while !used.insert(title).inserted
            seen[group.title] = number
            return Group(id: group.id, title: title, files: group.files)
        }
    }

    var needsReview: Bool { groups.count > 1 }

    /// A long-open preview is not consent to a different set of Drive files.
    /// Compare full location and metadata, independent of traversal order.
    func matches(_ fresh: Self) -> Bool {
        rootID == fresh.rootID && files.count == fresh.files.count && Set(files) == Set(fresh.files)
    }

    /// No automatic matching by name: the student chooses an existing course.
    /// Empty entries are kept out of the actual import mapping.
    static func mappingIsAvailable(_ mapping: [String: String], groups: [Group], categories: [String]) -> Bool {
        let groupIDs = Set(groups.map(\.id)), labels = Set(categories)
        return mapping.allSatisfy { key, value in
            groupIDs.contains(key) && !value.isEmpty && labels.contains(value)
        }
    }

    /// Use only reasons established by the import path. Do not display raw
    /// network errors, server responses, or guess at an unreadable backup.
    enum FailureReason: String, CaseIterable {
        case missingVersion = "无法确认备份的版本。"
        case categoryChanged = "所选分类已变更。"
        case fileSize = "文件大小超限或无法确认。"
        case unreadable = "备份内容无法读取或不支持此格式。"
        case temporarilyUnavailable = "Google Drive 暂时不可用。"
        case unconfirmed = "未能确认失败原因。"

        init(error: Error) {
            if let document = error as? DocumentError {
                switch document {
                case .large: self = .fileSize
                case .invalid, .unsupported, .pdf: self = .unreadable
                default: self = .unconfirmed
                }
            } else if let cloud = error as? CloudFailure, case .transient = cloud {
                self = .temporarilyUnavailable
            } else {
                self = .unconfirmed
            }
        }

        func message(in bundle: Bundle = .main) -> String {
            bundle.localizedString(forKey: rawValue, value: rawValue, table: "Documents")
        }
    }

    struct FailedFile: Identifiable, Equatable {
        // A provider ID is for stable UI identity, never displayed.
        let id: String
        let name: String
        let reason: FailureReason
    }

    struct Receipt: Identifiable {
        let id: String
        let title: String
        let category: String?
        var imported = 0
        var skipped = 0
        private(set) var failures: [FailedFile] = []
        var failed: Int { failures.count }

        init(id: String, title: String, category: String?) {
            self.id = id
            self.title = title
            self.category = category
        }

        mutating func recordFailure(_ file: CloudDrive.Backup, reason: FailureReason) {
            failures.append(FailedFile(id: file.id, name: file.name, reason: reason))
        }
    }

    /// Preserve the existing multi-source summary. When there is just one
    /// source, show details only when the student has a failure to recover.
    func shouldShowReceipts(_ receipts: [Receipt]) -> Bool {
        needsReview || receipts.contains { $0.failed > 0 }
    }
}

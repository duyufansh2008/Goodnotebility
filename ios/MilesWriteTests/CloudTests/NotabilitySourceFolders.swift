import XCTest
@testable import MilesWrite

extension CloudTests {
    func testNotabilityTraversalRetainsNestedSourcesAndSkipsRepeatedIDs() async throws {
        func folder(_ id: String, _ name: String) -> CloudDrive.Backup {
            .init(id: id, name: name, mimeType: CloudDrive.folderType,
                  modifiedTime: nil, size: nil, sha256Checksum: nil)
        }
        func pdf(_ id: String) -> CloudDrive.Backup {
            .init(id: id, name: "第一课.pdf", mimeType: "application/pdf",
                  modifiedTime: "version-1", size: "32", sha256Checksum: nil)
        }
        let root = folder("root", "备份")
        let biology = folder("bio", "生物")
        let chemistry = folder("chem", "化学")
        let chapter = folder("chapter", "复习")
        let repeated = pdf("same-id")
        let folders: [String: [CloudDrive.Backup]] = [
            "root": [biology, chemistry],
            "bio": [root, chapter, pdf("bio-note"), repeated],
            "chem": [pdf("chem-note"), repeated],
            "chapter": [pdf("chapter-note")]
        ]
        let files = try await CloudDrive.locatedBackups(in: "root") { id in
            guard let result = folders[id] else { throw CloudFailure.invalid }
            return result
        }
        XCTAssertEqual(files.count, 4)
        let byID = Dictionary(uniqueKeysWithValues: files.map { ($0.file.id, $0) })
        XCTAssertEqual(byID["bio-note"]?.relativePath, ["生物"])
        XCTAssertEqual(byID["chem-note"]?.relativePath, ["化学"])
        XCTAssertEqual(byID["chapter-note"]?.relativePath, ["生物", "复习"])
        XCTAssertEqual(byID["same-id"]?.folderID, "chem")
        let plan = NotabilityImportPlan(rootID: "root", files: files)
        XCTAssertTrue(plan.needsReview)
        XCTAssertEqual(plan.groups.count, 3)
        XCTAssertEqual(Set(plan.groups.map(\.title)), ["生物", "化学", "生物 / 复习"])
        XCTAssertEqual(plan.groups.first { $0.id == "chem" }?.files.count, 2)
        XCTAssertTrue(NotabilityImportPlan.mappingIsAvailable([:], groups: plan.groups, categories: []))
        XCTAssertTrue(NotabilityImportPlan.mappingIsAvailable(["bio": "Biology", "chem": "Chemistry"],
                                                               groups: plan.groups, categories: ["Biology", "Chemistry"]))
        XCTAssertFalse(NotabilityImportPlan.mappingIsAvailable(["bio": "Renamed"],
                                                                groups: plan.groups, categories: ["Biology"]))
        XCTAssertFalse(NotabilityImportPlan.mappingIsAvailable(["unknown": "Biology"],
                                                                groups: plan.groups, categories: ["Biology"]))
        XCTAssertFalse(NotabilityImportPlan.mappingIsAvailable(["bio": ""],
                                                                groups: plan.groups, categories: [""]))
        // Single-source imports still follow the original one-confirmation path,
        // while separate same-named Drive folders remain distinct choices.
        XCTAssertFalse(NotabilityImportPlan(rootID: "root", files: [files[0]]).needsReview)
        XCTAssertFalse(NotabilityImportPlan(rootID: "root", files: []).needsReview)
        let sameNamed = NotabilityImportPlan(rootID: "root", files: [
            .init(file: pdf("one"), folderID: "folder-a", relativePath: ["Notes"]),
            .init(file: pdf("two"), folderID: "folder-b", relativePath: ["Notes"]),
            .init(file: pdf("three"), folderID: "folder-c", relativePath: ["Notes (1)"])
        ])
        XCTAssertTrue(sameNamed.needsReview)
        XCTAssertEqual(Set(sameNamed.groups.map(\.id)).count, 3)
        XCTAssertEqual(Set(sameNamed.groups.map(\.title)).count, 3)
        XCTAssertEqual(sameNamed.groups.first { $0.id == "folder-a" }?.files.first?.id, "one")
    }

    func testNotabilityPreviewRejectsMovedUpdatedAndChangedFileLists() {
        let first = CloudDrive.Backup(id: "doc", name: "Lecture.pdf", mimeType: "application/pdf",
                                      modifiedTime: "v1", size: "32", sha256Checksum: nil)
        let second = CloudDrive.Backup(id: "doc2", name: "Lecture.pdf", mimeType: "application/pdf",
                                       modifiedTime: "v1", size: "48", sha256Checksum: "old")
        let a = CloudDrive.LocatedBackup(file: first, folderID: "bio", relativePath: ["Biology"])
        let b = CloudDrive.LocatedBackup(file: second, folderID: "chem", relativePath: ["Chemistry"])
        let confirmed = NotabilityImportPlan(rootID: "root", files: [a, b])
        func fresh(_ files: [CloudDrive.LocatedBackup], root: String = "root") -> NotabilityImportPlan {
            .init(rootID: root, files: files)
        }
        XCTAssertTrue(confirmed.matches(fresh([b, a])))
        XCTAssertFalse(confirmed.matches(fresh([a, b], root: "other-root")))
        XCTAssertFalse(confirmed.matches(fresh([a])))
        let moved = CloudDrive.LocatedBackup(file: first, folderID: "chem", relativePath: ["Chemistry"])
        XCTAssertFalse(confirmed.matches(fresh([moved, b])))
        let renamedFolder = CloudDrive.LocatedBackup(file: first, folderID: "bio", relativePath: ["Biology 2"])
        XCTAssertFalse(confirmed.matches(fresh([renamedFolder, b])))
        let updated = CloudDrive.Backup(id: first.id, name: first.name, mimeType: first.mimeType,
                                        modifiedTime: "v2", size: first.size, sha256Checksum: nil)
        XCTAssertFalse(confirmed.matches(fresh([.init(file: updated, folderID: "bio", relativePath: ["Biology"]), b])),
                       "Without a checksum, a changed modifiedTime still retires the old preview.")
        let hashChanged = CloudDrive.Backup(id: second.id, name: second.name, mimeType: second.mimeType,
                                            modifiedTime: second.modifiedTime, size: second.size, sha256Checksum: "new")
        XCTAssertFalse(confirmed.matches(fresh([a, .init(file: hashChanged, folderID: "chem", relativePath: ["Chemistry"])])))
        let added = CloudDrive.Backup(id: "more", name: first.name, mimeType: first.mimeType,
                                      modifiedTime: "v1", size: first.size, sha256Checksum: nil)
        XCTAssertFalse(confirmed.matches(fresh([a, b, .init(file: added, folderID: "bio", relativePath: ["Biology"])])))
    }
}
